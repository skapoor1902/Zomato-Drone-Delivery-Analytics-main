# Zomato Drone Delivery Analytics

**Analyzes whether drones are more cost-effective than traditional riders for food delivery.**

## Key Questions Answered
- Which orders can drones handle vs riders?
- How much money saved using drones?
- Best delivery strategies by distance/weather?
- ROI and feasibility analysis?

**Result:** 68% of orders are drone-feasible with significant cost savings on short distances.

## Project Components

- **`zomato_pg.sql`** - Main PostgreSQL script (tables, functions, analysis)
- **`connect_postgres.py`** - Optional Python export tool
- **Data files needed:**
  - `customers.csv` - Customer locations (GPS coordinates)
  - `restaurants.csv` - Restaurant locations and details
  - `orders.csv` - Historical orders with timing/weather data
  - `drones.csv` - Drone specifications (speed, range, payload)

## Requirements

**Essential:**
- PostgreSQL 12+
- Basic SQL knowledge

**Optional:**
- Python 3.7+ with `psycopg2` and `pandas`

## Quick Setup

### 1. Create Database
```bash
createdb zomato_drone
psql -d zomato_drone
```

### 2. Run Analysis Script
```bash
psql -d zomato_drone -f zomato_pg.sql
```

### 3. Import Data (use full paths)
```sql
\copy customers(customer_id, customer_name, lat, lon) FROM '/path/customers.csv' CSV HEADER;
\copy restaurants(restaurant_id, restaurant_name, lat, lon) FROM '/path/restaurants.csv' CSV HEADER;
\copy orders(order_id, customer_id, restaurant_id, order_time, delivered_time_min, weather_condition, distance, order_weight_kg) FROM '/path/orders.csv' CSV HEADER;
\copy drone_specs(drone_id, avg_speed_kmph, max_speed_kmph, battery_capacity_mAh, max_payload_kg, recharge_time_min, max_range_km) FROM '/path/drones.csv' CSV HEADER;
```

### 4. Generate Analysis
```bash
psql -d zomato_drone -f zomato_pg.sql
```

**Note:** If drone data lacks `max_range_km`, script auto-estimates from battery/speed.

## Generated Objects

**Core Tables:**
- `customers`, `restaurants`, `orders`, `drone_specs`, `cost_params`

**Analysis Function:**
- `haversine_km()` - GPS distance calculation

**Analysis Tables:**
- `order_enriched` - Orders with calculated distances
- `order_feasibility` - Conservative/realistic/optimistic drone viability  
- `cost_analysis` - Drone vs rider cost comparison
- `final_optimized_model` - Delivery method recommendations
- `final_with_premium` - Model with premium pricing options

**Performance:** Processes 15,000 orders in ~30 seconds with database indexes.

## Analysis Process

1. **Data Enrichment:** Calculate GPS distances, add defaults (1.2kg package weight), standardize weather
2. **Feasibility Check:** Evaluate distance, weight, weather constraints per drone capability
3. **Cost Calculation:** Compare drone vs rider costs (base + distance + time + maintenance)
4. **Optimization:** Test pricing strategies and delivery method selection
5. **Reporting:** Generate business insights by distance, time, restaurant performance

## Key Queries

### Feasibility Overview
```sql
SELECT COUNT(*) AS total_orders,
       SUM(realistic_feasible) AS drone_deliverable,
       ROUND(SUM(realistic_feasible) * 100.0 / COUNT(*), 2) AS feasibility_rate
FROM order_feasibility;
```

### Cost Savings
```sql
SELECT AVG(rider_cost_inr - drone_cost_inr) AS avg_savings_per_order,
       SUM(rider_cost_inr - drone_cost_inr) AS total_potential_savings
FROM cost_analysis WHERE is_drone_feasible = 1;
```

### Distance Analysis
```sql
SELECT 
    CASE 
        WHEN distance_km <= 2 THEN 'Short (0-2km)'
        WHEN distance_km <= 5 THEN 'Medium (2-5km)'  
        WHEN distance_km <= 10 THEN 'Long (5-10km)'
        ELSE 'Very Long (10km+)'
    END as distance_category,
    COUNT(*) as total_orders,
    SUM(is_drone_feasible) as drone_possible,
    ROUND(SUM(is_drone_feasible) * 100.0 / COUNT(*), 2) as success_rate
FROM cost_analysis
GROUP BY 1 ORDER BY MIN(distance_km);
```

### Results Exploration
```sql
SELECT * FROM final_optimized_model LIMIT 50;
```

## Customization Options

### Cost Parameters
Adjust `cost_params` table values:
- Base cost per delivery
- Cost per kilometer (fuel/electricity)  
- Cost per minute (time value)
- Maintenance costs

### Drone Specifications
- Auto-estimates range from battery capacity + speed
- Replace with actual flight test data for accuracy
- Consider payload weight impact on battery

### Geographic Considerations
- Uses straight-line distances (good for drones)
- Add PostGIS for advanced geo-analysis
- Consider no-fly zones and traffic patterns
- Default rider speed: 20 km/h (adjustable)

### Enhancement Ideas
**Quick wins:** Weather API integration, web dashboard, better battery modeling
**Advanced:** Route optimization (pgRouting), ML prediction models, fleet management

## About

Built to analyze drone delivery feasibility using real data rather than theoretical models. Designed for practical business decision-making with readable code and actionable results.

**Author:** Shaurya Kapoor
**License:** MIT - use freely, feedback welcome
