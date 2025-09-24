-- PostgreSQL version of your MySQL script
-- Run in psql (psql -d postgres -f thisfile.sql) or paste into psql/pgAdmin
-- Step 0: Create DB and connect (run in psql)
CREATE DATABASE zomato_drone;
\c zomato_drone;

-- customers & restaurants
CREATE TABLE IF NOT EXISTS customers (
  customer_id BIGINT PRIMARY KEY,
  customer_name VARCHAR(50),
  lat DOUBLE PRECISION NOT NULL,
  lon DOUBLE PRECISION NOT NULL
);

CREATE TABLE IF NOT EXISTS restaurants (
  restaurant_id BIGINT PRIMARY KEY,
  restaurant_name VARCHAR(50),
  lat DOUBLE PRECISION NOT NULL,
  lon DOUBLE PRECISION NOT NULL
);

CREATE TABLE IF NOT EXISTS orders (
  order_id BIGINT PRIMARY KEY,
  customer_id BIGINT REFERENCES customers(customer_id),
  restaurant_id BIGINT REFERENCES restaurants(restaurant_id),
  order_time TIMESTAMP,
  delivered_time_min TIMESTAMP,          -- actual rider delivery time (if available)
  weather_condition TEXT,
  distance DOUBLE PRECISION,
  order_weight_kg DOUBLE PRECISION      -- if not present, we'll default later
);

-- drone_specs: added max_range_km (may be provided in CSV or estimated)
CREATE TABLE IF NOT EXISTS drone_specs (
  drone_id INT PRIMARY KEY,
  avg_speed_kmph DOUBLE PRECISION,
  max_speed_kmph DOUBLE PRECISION,
  battery_capacity_mAh INT,
  max_payload_kg DOUBLE PRECISION,
  recharge_time_min INT,
  max_range_km DOUBLE PRECISION     -- optional; we'll estimate if not provided
);

CREATE TABLE IF NOT EXISTS cost_params (
  mode VARCHAR(20) PRIMARY KEY,
  base_inr DOUBLE PRECISION,
  per_km_inr DOUBLE PRECISION,
  per_min_inr DOUBLE PRECISION,
  maintenance_inr DOUBLE PRECISION
);

-- seed cost params
TRUNCATE TABLE cost_params;
INSERT INTO cost_params (mode, base_inr, per_km_inr, per_min_inr, maintenance_inr)
VALUES
 ('rider', 20, 4, 0.5, 2),
 ('drone', 40, 6, 0.2, 8);

-- --------------------
-- Data load (use psql \copy)
-- Example (run from psql; adjust file paths). If using pgAdmin, use the import dialog.
-- \copy customers(customer_id, customer_name, lat, lon) FROM '/absolute/path/customers.csv' CSV HEADER;
-- \copy restaurants(restaurant_id, restaurant_name, lat, lon) FROM '/absolute/path/restaurants.csv' CSV HEADER;
-- \copy orders(order_id, customer_id, restaurant_id, order_time, delivered_time_min, weather_condition, distance, order_weight_kg) FROM '/absolute/path/orders.csv' CSV HEADER;
-- \copy drone_specs(drone_id, avg_speed_kmph, max_speed_kmph, battery_capacity_mAh, max_payload_kg, recharge_time_min, max_range_km) FROM '/absolute/path/drones.csv' CSV HEADER;
-- If your CSV does NOT include max_range_km, leave it out; we'll estimate it below.

-- --------------------
-- Haversine distance function (km)
CREATE OR REPLACE FUNCTION haversine_km(
    lat1 DOUBLE PRECISION, lon1 DOUBLE PRECISION,
    lat2 DOUBLE PRECISION, lon2 DOUBLE PRECISION
) RETURNS DOUBLE PRECISION AS $$
DECLARE
    dlat DOUBLE PRECISION;
    dlon DOUBLE PRECISION;
    a DOUBLE PRECISION;
    c DOUBLE PRECISION;
BEGIN
    dlat := radians(lat2 - lat1);
    dlon := radians(lon2 - lon1);
    a := sin(dlat/2)^2 + cos(radians(lat1)) * cos(radians(lat2)) * sin(dlon/2)^2;
    c := 2 * asin(sqrt(a));
    RETURN 6371 * c;
END;
$$ LANGUAGE plpgsql IMMUTABLE;

-- --------------------
-- Add total_time_taken column (INTERVAL)
ALTER TABLE orders
  ADD COLUMN IF NOT EXISTS total_time_taken INTERVAL;

-- Compute total_time_taken where both timestamps present
UPDATE orders
SET total_time_taken = delivered_time_min - order_time
WHERE delivered_time_min IS NOT NULL AND order_time IS NOT NULL;

-- Indexes to speed queries
CREATE INDEX IF NOT EXISTS ix_orders_restaurant ON orders(restaurant_id);
CREATE INDEX IF NOT EXISTS ix_orders_customer ON orders(customer_id);
CREATE INDEX IF NOT EXISTS ix_orders_time ON orders(order_time);
CREATE INDEX IF NOT EXISTS ix_customers_location ON customers(lat, lon);
CREATE INDEX IF NOT EXISTS ix_restaurants_location ON restaurants(lat, lon);

-- --------------------
-- Build order_enriched (derived table) with calculated fields
DROP TABLE IF EXISTS order_enriched;
CREATE TABLE order_enriched AS
SELECT
  o.order_id,
  o.customer_id,
  o.restaurant_id,
  o.order_time,
  o.delivered_time_min,
  (o.delivered_time_min - o.order_time) AS total_time_taken,
  COALESCE(NULLIF(trim(o.weather_condition), ''), 'Clear') AS weather_condition,
  COALESCE(o.order_weight_kg, 1.2) AS order_weight_kg,
  haversine_km(r.lat, r.lon, c.lat, c.lon) AS distance_km
FROM orders o
JOIN restaurants r ON o.restaurant_id = r.restaurant_id
JOIN customers c ON o.customer_id = c.customer_id
ORDER BY o.order_id
LIMIT 15000;     -- keep same limit as original

-- indexes on order_enriched
CREATE INDEX IF NOT EXISTS ix_distance ON order_enriched(distance_km);
CREATE INDEX IF NOT EXISTS ix_weight ON order_enriched(order_weight_kg);
CREATE INDEX IF NOT EXISTS ix_weather ON order_enriched (left(weather_condition,20));

-- quick summary stats
SELECT 
    COUNT(*) AS total_orders,
    COUNT(DISTINCT customer_id) AS unique_customers,
    COUNT(DISTINCT restaurant_id) AS unique_restaurants,
    ROUND(AVG(distance_km)::numeric, 2) AS avg_distance_km,
    ROUND(MIN(distance_km)::numeric, 2) AS min_distance_km,
    ROUND(MAX(distance_km)::numeric, 2) AS max_distance_km
FROM order_enriched;

-- If drone_specs doesn't have max_range_km provided, estimate it from battery capacity
-- Estimation formula (adjustable): estimated_range_km = avg_speed_kmph * (battery_capacity_mAh / 1000) * 0.2
-- (Assumes ~0.2 hours flight per 1000mAh; replace with real data if available)
ALTER TABLE drone_specs ADD COLUMN IF NOT EXISTS max_range_km DOUBLE PRECISION;

UPDATE drone_specs
SET max_range_km = COALESCE(max_range_km,
    CASE 
        WHEN battery_capacity_mAh IS NOT NULL AND avg_speed_kmph IS NOT NULL
        THEN avg_speed_kmph * (battery_capacity_mAh::double precision / 1000.0) * 0.2
        ELSE NULL
    END
)
WHERE max_range_km IS NULL;

-- Drone specs quick stats (works if max_range_km exists)
SELECT 
    COUNT(*) AS total_drones,
    ROUND(AVG(max_range_km)::numeric, 2) AS avg_range_km,
    ROUND(MIN(max_range_km)::numeric, 2) AS min_range_km,
    ROUND(MAX(max_range_km)::numeric, 2) AS max_range_km,
    ROUND(AVG(max_payload_kg)::numeric, 2) AS avg_payload_kg,
    ROUND(MIN(max_payload_kg)::numeric, 2) AS min_payload_kg,
    ROUND(MAX(max_payload_kg)::numeric, 2) AS max_payload_kg
FROM drone_specs;

-- Weather distribution
SELECT 
    weather_condition,
    COUNT(*) AS order_count,
    ROUND(COUNT(*) * 100.0 / (SELECT COUNT(*) FROM order_enriched)::numeric, 2) AS percentage
FROM order_enriched 
GROUP BY weather_condition
ORDER BY order_count DESC;

-- Distance range buckets
SELECT 
    CASE 
        WHEN distance_km <= 1 THEN '0-1km'
        WHEN distance_km <= 2 THEN '1-2km'
        WHEN distance_km <= 5 THEN '2-5km'
        WHEN distance_km <= 10 THEN '5-10km'
        WHEN distance_km <= 15 THEN '10-15km'
        ELSE '15km+'
    END AS distance_range,
    COUNT(*) AS order_count,
    ROUND(COUNT(*) * 100.0 / (SELECT COUNT(*) FROM order_enriched)::numeric, 2) AS percentage
FROM order_enriched
GROUP BY 1
ORDER BY MIN(distance_km);

-- --------------------
-- Feasibility analysis (conservative/realistic/optimistic)
DROP TABLE IF EXISTS order_feasibility;
CREATE TABLE order_feasibility AS
SELECT 
    oe.order_id,
    oe.distance_km,
    oe.order_weight_kg,
    oe.weather_condition,
    
    -- Conservative feasibility: Can the weakest drone handle this?
    CASE 
        WHEN (2 * oe.distance_km) <= (SELECT MIN(max_range_km) FROM drone_specs WHERE max_range_km IS NOT NULL)
         AND oe.order_weight_kg <= (SELECT MIN(max_payload_kg) FROM drone_specs WHERE max_payload_kg IS NOT NULL)
         AND oe.weather_condition NOT IN ('Stormy','Heavy Rain','Gale')
        THEN 1 ELSE 0 
    END AS conservative_feasible,
    
    -- Optimistic feasibility: Can the best drone handle this?
    CASE 
        WHEN (2 * oe.distance_km) <= (SELECT MAX(max_range_km) FROM drone_specs WHERE max_range_km IS NOT NULL)
         AND oe.order_weight_kg <= (SELECT MAX(max_payload_kg) FROM drone_specs WHERE max_payload_kg IS NOT NULL)
         AND oe.weather_condition NOT IN ('Stormy','Heavy Rain','Gale')
        THEN 1 ELSE 0 
    END AS optimistic_feasible,
    
    -- Realistic feasibility: Can average drone handle this?
    CASE 
        WHEN (2 * oe.distance_km) <= (SELECT AVG(max_range_km) FROM drone_specs WHERE max_range_km IS NOT NULL)
         AND oe.order_weight_kg <= (SELECT AVG(max_payload_kg) FROM drone_specs WHERE max_payload_kg IS NOT NULL)
         AND oe.weather_condition NOT IN ('Stormy','Heavy Rain','Gale')
        THEN 1 ELSE 0 
    END AS realistic_feasible,
    
    -- Calculate estimated times (minutes)
    ROUND((oe.distance_km * 2) / (SELECT AVG(avg_speed_kmph) FROM drone_specs WHERE avg_speed_kmph IS NOT NULL) * 60.0, 1) AS estimated_drone_time_min,
    ROUND((oe.distance_km / 20.0) * 60.0, 1) AS estimated_rider_time_min  -- Assume 20 kmph for riders
FROM order_enriched oe;

CREATE INDEX IF NOT EXISTS ix_feasibility_realistic ON order_feasibility(realistic_feasible);

-- Feasibility summary
SELECT 
    'DRONE FEASIBILITY ANALYSIS' AS analysis_type,
    COUNT(*) AS total_orders,
    SUM(conservative_feasible) AS definitely_feasible,
    SUM(realistic_feasible) AS probably_feasible,
    SUM(optimistic_feasible) AS potentially_feasible,
    ROUND(SUM(conservative_feasible) * 100.0 / COUNT(*)::numeric, 2) AS conservative_rate_percent,
    ROUND(SUM(realistic_feasible) * 100.0 / COUNT(*)::numeric, 2) AS realistic_rate_percent,
    ROUND(SUM(optimistic_feasible) * 100.0 / COUNT(*)::numeric, 2) AS optimistic_rate_percent
FROM order_feasibility;

-- --------------------
-- Cost analysis (rider vs drone)
DROP TABLE IF EXISTS cost_analysis;
CREATE TABLE cost_analysis AS
SELECT 
    orf.order_id,
    orf.distance_km,
    orf.realistic_feasible AS is_drone_feasible,
    orf.estimated_drone_time_min,
    orf.estimated_rider_time_min,
    
    -- Rider cost calculation
    (SELECT base_inr FROM cost_params WHERE mode = 'rider') + 
    (SELECT per_km_inr FROM cost_params WHERE mode = 'rider') * orf.distance_km + 
    (SELECT per_min_inr FROM cost_params WHERE mode = 'rider') * orf.estimated_rider_time_min + 
    (SELECT maintenance_inr FROM cost_params WHERE mode = 'rider') AS rider_cost_inr,
    
    -- Drone cost calculation (only for feasible orders)
    CASE WHEN orf.realistic_feasible = 1 THEN
        (SELECT base_inr FROM cost_params WHERE mode = 'drone') + 
        (SELECT per_km_inr FROM cost_params WHERE mode = 'drone') * (orf.distance_km * 2) + -- round trip
        (SELECT per_min_inr FROM cost_params WHERE mode = 'drone') * orf.estimated_drone_time_min + 
        (SELECT maintenance_inr FROM cost_params WHERE mode = 'drone')
    ELSE NULL END AS drone_cost_inr
FROM order_feasibility orf;

-- Add savings column if not exists
ALTER TABLE cost_analysis ADD COLUMN IF NOT EXISTS savings_inr DOUBLE PRECISION;

UPDATE cost_analysis 
SET savings_inr = CASE 
    WHEN is_drone_feasible = 1 THEN rider_cost_inr - drone_cost_inr 
    ELSE NULL 
END;

-- Cost savings summary
SELECT 
    'COST SAVINGS ANALYSIS' AS analysis_type,
    COUNT(*) AS total_orders,
    SUM(is_drone_feasible) AS drone_feasible_orders,
    ROUND(AVG(rider_cost_inr)::numeric, 2) AS avg_rider_cost_inr,
    ROUND(AVG(CASE WHEN is_drone_feasible = 1 THEN drone_cost_inr END)::numeric, 2) AS avg_drone_cost_inr,
    ROUND(AVG(CASE WHEN is_drone_feasible = 1 THEN savings_inr END)::numeric, 2) AS avg_savings_per_drone_order,
    ROUND(SUM(CASE WHEN is_drone_feasible = 1 THEN savings_inr ELSE 0 END)::numeric, 2) AS total_potential_savings_inr,
    ROUND(SUM(rider_cost_inr)::numeric, 2) AS total_current_rider_costs,
    ROUND(
        SUM(CASE WHEN is_drone_feasible = 1 THEN savings_inr ELSE 0 END) * 100.0 / 
        NULLIF(SUM(rider_cost_inr),0)::numeric, 2
    ) AS potential_cost_reduction_percent
FROM cost_analysis;

-- Business insights by distance ranges
SELECT 
    CASE 
        WHEN distance_km <= 2 THEN '0-2km'
        WHEN distance_km <= 5 THEN '2-5km'
        WHEN distance_km <= 10 THEN '5-10km'
        ELSE '10km+'
    END AS distance_range,
    COUNT(*) AS total_orders,
    SUM(is_drone_feasible) AS drone_feasible,
    ROUND(SUM(is_drone_feasible) * 100.0 / COUNT(*)::numeric, 2) AS feasibility_rate_percent,
    ROUND(AVG(CASE WHEN is_drone_feasible = 1 THEN savings_inr END)::numeric, 2) AS avg_savings_inr,
    ROUND(SUM(CASE WHEN is_drone_feasible = 1 THEN savings_inr ELSE 0 END)::numeric, 2) AS total_savings_inr
FROM cost_analysis
GROUP BY 1
ORDER BY MIN(distance_km);

-- Hourly analysis (use EXTRACT)
SELECT 
    EXTRACT(HOUR FROM oe.order_time)::int AS hour_of_day,
    COUNT(*) AS total_orders,
    SUM(ca.is_drone_feasible) AS drone_feasible_orders,
    ROUND(SUM(ca.is_drone_feasible) * 100.0 / COUNT(*)::numeric, 2) AS drone_feasibility_percent,
    ROUND(SUM(CASE WHEN ca.is_drone_feasible = 1 THEN ca.savings_inr ELSE 0 END)::numeric, 2) AS hourly_savings_inr
FROM cost_analysis ca
JOIN order_enriched oe ON ca.order_id = oe.order_id
GROUP BY 1
ORDER BY hour_of_day;

-- Restaurant performance analysis
SELECT 
    r.restaurant_name,
    COUNT(*) AS total_orders,
    SUM(ca.is_drone_feasible) AS drone_feasible_orders,
    ROUND(SUM(ca.is_drone_feasible) * 100.0 / COUNT(*)::numeric, 2) AS feasibility_rate,
    ROUND(AVG(oe.distance_km)::numeric, 2) AS avg_distance_km,
    ROUND(SUM(CASE WHEN ca.is_drone_feasible = 1 THEN ca.savings_inr ELSE 0 END)::numeric, 2) AS total_savings_inr
FROM cost_analysis ca
JOIN order_enriched oe ON ca.order_id = oe.order_id
JOIN restaurants r ON oe.restaurant_id = r.restaurant_id
GROUP BY r.restaurant_id, r.restaurant_name
HAVING COUNT(*) >= 10  -- Only restaurants with at least 10 orders
ORDER BY total_savings_inr DESC
LIMIT 20;

-- Save original cost params
DROP TABLE IF EXISTS original_cost_params;
CREATE TABLE original_cost_params AS TABLE cost_params;

-- Optimize costs (update cost_params)
UPDATE cost_params SET 
    base_inr = 15,
    per_km_inr = 2,
    per_min_inr = 0.05,
    maintenance_inr = 2
WHERE mode = 'drone';

UPDATE cost_params SET 
    base_inr = 18,
    per_km_inr = 3.5,
    per_min_inr = 0.4,
    maintenance_inr = 1.5
WHERE mode = 'rider';

-- Final optimized model
DROP TABLE IF EXISTS final_optimized_model;
CREATE TABLE final_optimized_model AS
SELECT 
    odf.order_id,
    odf.distance_km,
    odf.realistic_feasible,
    odf.estimated_drone_time_min,
    odf.estimated_rider_time_min,
    
    -- Rider cost with new parameters
    18 + odf.distance_km * 3.5 + odf.estimated_rider_time_min * 0.4 + 1.5 AS rider_cost_inr,
    
    -- Drone cost (only for feasible orders)
    CASE WHEN odf.realistic_feasible = 1 THEN
        15 + (odf.distance_km * 2) * 2 + odf.estimated_drone_time_min * 0.05 + 2
    ELSE NULL END AS drone_cost_inr,
    
    CASE WHEN odf.realistic_feasible = 1 THEN 'DRONE' ELSE 'RIDER' END AS delivery_method,
    
    -- Actual delivery cost
    CASE 
        WHEN odf.realistic_feasible = 1 THEN 
            15 + (odf.distance_km * 2) * 2 + odf.estimated_drone_time_min * 0.05 + 2
        ELSE 
            18 + odf.distance_km * 3.5 + odf.estimated_rider_time_min * 0.4 + 1.5
    END AS actual_delivery_cost,
    
    -- Customer charge (same as rider cost)
    18 + odf.distance_km * 3.5 + odf.estimated_rider_time_min * 0.4 + 1.5 AS customer_charge,
    
    -- Profit per order
    CASE 
        WHEN odf.realistic_feasible = 1 THEN 
            (18 + odf.distance_km * 3.5 + odf.estimated_rider_time_min * 0.4 + 1.5) - 
            (15 + (odf.distance_km * 2) * 2 + odf.estimated_drone_time_min * 0.05 + 2)
        ELSE 0
    END AS profit_per_order
FROM order_feasibility odf;

-- Add premium model: small premium for drone deliveries
DROP TABLE IF EXISTS final_with_premium;
CREATE TABLE final_with_premium AS
SELECT 
    fom.*,
    CASE WHEN delivery_method = 'DRONE' THEN customer_charge + (distance_km * 1) ELSE customer_charge END AS customer_charge_with_premium,
    CASE WHEN delivery_method = 'DRONE' THEN (customer_charge + (distance_km * 1)) - actual_delivery_cost ELSE 0 END AS profit_with_premium
FROM final_optimized_model fom;

-- Final model summary (use to_char for formatting)
SELECT 
    'FINAL MODEL WITH MINIMAL PREMIUM' AS final_model,
    COUNT(*) AS total_orders,
    SUM(CASE WHEN delivery_method = 'DRONE' THEN 1 ELSE 0 END) AS drone_orders,
    ROUND(SUM(profit_per_order)::numeric, 2) AS profit_without_premium,
    ROUND(SUM(profit_with_premium)::numeric, 2) AS profit_with_minimal_premium,
    ROUND(AVG(CASE WHEN delivery_method = 'DRONE' THEN customer_charge_with_premium - customer_charge END)::numeric, 2) AS avg_premium_per_drone_order,
    CASE 
        WHEN SUM(profit_with_premium) > 0 THEN 'SUCCESS! Monthly profit: ₹' || to_char(SUM(profit_with_premium), 'FM99999990.00')
        ELSE 'Need to increase premium or reduce costs further'
    END AS final_result
FROM final_with_premium;

-- Detailed final rows with dimensions and metrics
SELECT 
    fom.order_id,
    fom.distance_km,
    fom.delivery_method,
    fom.profit_per_order,
    fom.customer_charge,
    fom.rider_cost_inr,
    fom.drone_cost_inr,
    fom.actual_delivery_cost,
    oe.order_time,
    oe.weather_condition,
    oe.order_weight_kg,
    oe.customer_id,
    oe.restaurant_id,
    oe.order_time::date AS order_date,
    EXTRACT(HOUR FROM oe.order_time)::int AS order_hour,
    trim(TO_CHAR(oe.order_time, 'Day')) AS day_name,
    trim(TO_CHAR(oe.order_time, 'Month')) AS month_name,
    CASE 
        WHEN fom.distance_km <= 2 THEN '0-2km'
        WHEN fom.distance_km <= 5 THEN '2-5km'
        WHEN fom.distance_km <= 10 THEN '5-10km'
        ELSE '10km+'
    END AS distance_range,
    CASE 
        WHEN EXTRACT(HOUR FROM oe.order_time) BETWEEN 12 AND 15 THEN 'Lunch Peak'
        WHEN EXTRACT(HOUR FROM oe.order_time) BETWEEN 19 AND 22 THEN 'Dinner Peak'
        ELSE 'Off Peak'
    END AS time_period,
    CASE 
        WHEN fom.profit_per_order > 0 THEN 'Profitable'
        WHEN fom.profit_per_order = 0 THEN 'Break Even'
        ELSE 'Loss'
    END AS profitability_status,
    fom.rider_cost_inr - fom.actual_delivery_cost AS cost_savings,
    fom.estimated_drone_time_min,
    fom.estimated_rider_time_min,
    CASE 
        WHEN fom.delivery_method = 'DRONE' THEN fom.estimated_rider_time_min - fom.estimated_drone_time_min
        ELSE 0
    END AS time_saved_minutes
FROM final_optimized_model fom
JOIN order_enriched oe ON fom.order_id = oe.order_id
ORDER BY oe.order_time DESC
LIMIT 15000;
