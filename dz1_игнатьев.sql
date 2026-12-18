-- Домашнее задание 1. Игнатьев Алексей.
SET search_path TO dz1;

-- Задача 1. Когорты и ретеншн.
WITH purchases AS (
    SELECT DISTINCT customer_id, date_trunc('month', created_at)::date AS purchase_month
    FROM orders
    WHERE status <> 'cancelled'
),
activity AS (
    SELECT customer_id, purchase_month,
           min(purchase_month) OVER (PARTITION BY customer_id) AS cohort_month
    FROM purchases
),
monthly AS (
    SELECT cohort_month, purchase_month, count(*) AS active_customers
    FROM activity
    GROUP BY cohort_month, purchase_month
),
retention AS (
    SELECT c.cohort_month, c.active_customers AS cohort_size, m.month_number,
           CASE WHEN t.purchase_month < date '2025-01-01'
                THEN round(100.0 * coalesce(a.active_customers, 0) / c.active_customers, 1)
           END AS pct
    FROM monthly c
    CROSS JOIN generate_series(0, 6) AS m(month_number)
    CROSS JOIN LATERAL (
        SELECT (c.cohort_month + m.month_number * interval '1 month')::date AS purchase_month
    ) t
    LEFT JOIN monthly a
        ON a.cohort_month = c.cohort_month AND a.purchase_month = t.purchase_month
    WHERE c.purchase_month = c.cohort_month
)
SELECT cohort_month, cohort_size,
       max(pct) FILTER (WHERE month_number = 0) AS month_0,
       max(pct) FILTER (WHERE month_number = 1) AS month_1,
       max(pct) FILTER (WHERE month_number = 2) AS month_2,
       max(pct) FILTER (WHERE month_number = 3) AS month_3,
       max(pct) FILTER (WHERE month_number = 4) AS month_4,
       max(pct) FILTER (WHERE month_number = 5) AS month_5,
       max(pct) FILTER (WHERE month_number = 6) AS month_6
FROM retention
GROUP BY cohort_month, cohort_size
ORDER BY cohort_month;

-- Задача 2а. Воронка за весь период.
WITH steps(step, event_type) AS (
    VALUES (1, 'view'), (2, 'cart'), (3, 'order')
),
counts AS (
    SELECT event_type, count(DISTINCT customer_id) AS clients
    FROM events
    GROUP BY event_type
)
SELECT step, event_type, coalesce(clients, 0) AS clients,
       round(100.0 * coalesce(clients, 0)
             / nullif(lag(coalesce(clients, 0)) OVER funnel, 0), 2) AS pct_from_previous,
       round(100.0 * coalesce(clients, 0)
             / nullif(first_value(coalesce(clients, 0)) OVER funnel, 0), 2) AS pct_from_first
FROM steps
LEFT JOIN counts USING (event_type)
WINDOW funnel AS (ORDER BY step)
ORDER BY step;

-- Задача 2б. Воронка по неделям.
WITH weekly AS (
    SELECT date_trunc('week', created_at)::date AS week_start,
           count(DISTINCT created_at::date) AS event_days,
           count(DISTINCT customer_id) FILTER (WHERE event_type = 'view') AS viewers,
           count(DISTINCT customer_id) FILTER (WHERE event_type = 'cart') AS cart_users,
           count(DISTINCT customer_id) FILTER (WHERE event_type = 'order') AS buyers
    FROM events
    GROUP BY 1
)
SELECT week_start, event_days, viewers, cart_users, buyers,
       round(100.0 * cart_users / nullif(viewers, 0), 2) AS view_to_cart_pct,
       round(100.0 * buyers / nullif(cart_users, 0), 2) AS cart_to_order_pct,
       round(100.0 * buyers / nullif(viewers, 0), 2) AS view_to_order_pct
FROM weekly
ORDER BY week_start;

-- Задача 3а. Дневная выручка.
WITH revenue_by_day AS (
    SELECT o.created_at::date AS day, sum(i.quantity * i.unit_price) AS revenue
    FROM orders o
    JOIN order_items i USING (order_id)
    WHERE o.status <> 'cancelled'
      AND o.created_at >= timestamp '2024-01-01'
      AND o.created_at < timestamp '2025-01-01'
    GROUP BY 1
),
daily AS (
    SELECT date '2024-01-01' + n AS day, coalesce(r.revenue, 0)::numeric(16, 2) AS revenue
    FROM generate_series(0, date '2024-12-31' - date '2024-01-01') AS g(n)
    LEFT JOIN revenue_by_day r ON r.day = date '2024-01-01' + n
)
SELECT day, revenue,
       round(avg(revenue) OVER (
           ORDER BY day ROWS BETWEEN 6 PRECEDING AND CURRENT ROW
       ), 2) AS moving_avg_7d,
       sum(revenue) OVER (
           PARTITION BY date_trunc('month', day::timestamp)
           ORDER BY day ROWS UNBOUNDED PRECEDING
       ) AS month_to_date
FROM daily
ORDER BY day;

-- Задача 3б. Три категории с наибольшей выручкой.
WITH monthly AS (
    SELECT date_trunc('month', o.created_at)::date AS revenue_month, p.category,
           sum(i.quantity * i.unit_price) AS revenue
    FROM orders o
    JOIN order_items i USING (order_id)
    JOIN products p USING (product_id)
    WHERE o.status <> 'cancelled'
      AND o.created_at >= timestamp '2024-01-01'
      AND o.created_at < timestamp '2025-01-01'
    GROUP BY 1, 2
),
ranked AS (
    SELECT m.revenue_month, m.category, m.revenue,
           row_number() OVER (
               PARTITION BY m.revenue_month ORDER BY m.revenue DESC, m.category
           ) AS place,
           round(100.0 * m.revenue
                 / sum(m.revenue) OVER (PARTITION BY m.revenue_month), 2) AS month_share_pct,
           round(100.0 * (m.revenue - coalesce(p.revenue, 0))
                 / nullif(p.revenue, 0), 2) AS month_change_pct
    FROM monthly m
    LEFT JOIN monthly p
        ON p.category = m.category
       AND p.revenue_month = (m.revenue_month - interval '1 month')::date
)
SELECT revenue_month, place, category, revenue, month_share_pct, month_change_pct
FROM ranked
WHERE place <= 3
ORDER BY revenue_month, place;

-- Задача 4. Индексы создаются после снятия исходных планов.
BEGIN;

-- Задача 4.1. Исходный и оптимизированный запросы.
EXPLAIN (ANALYZE, BUFFERS)
SELECT event_type, count(*)
FROM events
WHERE created_at::date = '2024-12-10'
GROUP BY event_type;

CREATE INDEX events_created_at_idx ON events (created_at);

EXPLAIN (ANALYZE, BUFFERS)
SELECT event_type, count(*)
FROM events
WHERE created_at >= timestamp '2024-12-10'
  AND created_at < timestamp '2024-12-11'
GROUP BY event_type;

-- Задача 4.2. Исходный и оптимизированный запросы.
EXPLAIN (ANALYZE, BUFFERS)
SELECT event_id, event_type, product_id, created_at
FROM events
WHERE customer_id = 777
ORDER BY created_at DESC
LIMIT 20;

CREATE INDEX events_customer_created_at_idx ON events (customer_id, created_at);

EXPLAIN (ANALYZE, BUFFERS)
SELECT event_id, event_type, product_id, created_at
FROM events
WHERE customer_id = 777
ORDER BY created_at DESC
LIMIT 20;

-- Задача 4.3. Исходный и оптимизированный запросы.
EXPLAIN (ANALYZE, BUFFERS)
SELECT *
FROM customers
WHERE lower(email) = 'user4242@example.com';

CREATE INDEX customers_lower_email_idx ON customers (lower(email));
ANALYZE customers;

EXPLAIN (ANALYZE, BUFFERS)
SELECT *
FROM customers
WHERE lower(email) = 'user4242@example.com';

-- Восстанавливаем исходное состояние таблиц перед задачей 5.
ROLLBACK;

-- Задача 5г. Партиционированная копия.
BEGIN;

CREATE TABLE events_part (
    LIKE events INCLUDING CONSTRAINTS,
    PRIMARY KEY (created_at, event_id),
    FOREIGN KEY (customer_id) REFERENCES customers (customer_id),
    FOREIGN KEY (product_id) REFERENCES products (product_id)
) PARTITION BY RANGE (created_at);

CREATE TABLE events_part_2024_10 PARTITION OF events_part
    FOR VALUES FROM ('2024-10-01') TO ('2024-11-01');
CREATE TABLE events_part_2024_11 PARTITION OF events_part
    FOR VALUES FROM ('2024-11-01') TO ('2024-12-01');
CREATE TABLE events_part_2024_12 PARTITION OF events_part
    FOR VALUES FROM ('2024-12-01') TO ('2025-01-01');

INSERT INTO events_part (event_id, customer_id, event_type, product_id, created_at)
SELECT event_id, customer_id, event_type, product_id, created_at FROM events;

CREATE INDEX events_part_customer_created_at_idx ON events_part (customer_id, created_at);
ANALYZE events_part;

-- Задача 5г. Воронка за 25–31 декабря.
EXPLAIN (ANALYZE, BUFFERS)
WITH daily AS (
    SELECT created_at::date AS day,
           count(DISTINCT customer_id) FILTER (WHERE event_type = 'view') AS viewers,
           count(DISTINCT customer_id) FILTER (WHERE event_type = 'cart') AS cart_users,
           count(DISTINCT customer_id) FILTER (WHERE event_type = 'order') AS buyers
    FROM events_part
    WHERE created_at >= timestamp '2024-12-25'
      AND created_at < timestamp '2025-01-01'
    GROUP BY 1
)
SELECT day, viewers, cart_users, buyers,
       round(100.0 * cart_users / nullif(viewers, 0), 2) AS view_to_cart_pct,
       round(100.0 * buyers / nullif(cart_users, 0), 2) AS cart_to_order_pct,
       round(100.0 * buyers / nullif(viewers, 0), 2) AS view_to_order_pct
FROM daily
ORDER BY day;

-- Задача 5г. История клиента за 15 ноября – 14 декабря.
EXPLAIN (ANALYZE, BUFFERS)
SELECT event_id, event_type, product_id, created_at
FROM events_part
WHERE customer_id = 777
  AND created_at >= timestamp '2024-11-15'
  AND created_at < timestamp '2024-12-15'
ORDER BY created_at DESC;

COMMIT;

-- Задача 5г. Удаление строк. Откат не входит в замер.
BEGIN;
SELECT clock_timestamp() AS started_at;
DELETE FROM events_part
WHERE created_at >= timestamp '2024-10-01'
  AND created_at < timestamp '2024-11-01';
SELECT clock_timestamp() AS finished_at;
ROLLBACK;

-- Задача 5г. Отключение и удаление партиции. Откат не входит в замер.
BEGIN;
SELECT clock_timestamp() AS started_at;
ALTER TABLE events_part DETACH PARTITION events_part_2024_10;
DROP TABLE events_part_2024_10;
SELECT clock_timestamp() AS finished_at;
ROLLBACK;
