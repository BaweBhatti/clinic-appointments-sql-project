# Clinic Appointments: SQL Server Data Cleaning and No-Show Analysis

A portfolio project that takes a messy appointment export, cleans it with SQL Server (T-SQL), and analyzes no-show patterns. The cleaned data feeds an Excel dashboard.

> **All data in this project is fictional.** Patient IDs are invented codes. No real patient, employer, or client data was used.

## The problem

A small clinic exports its appointments to a spreadsheet, but the export is unreliable:

| Issue in the raw file | Count |
|---|---|
| Rows loaded | 824 |
| Exact duplicate rows (same AppointmentID) | 24 |
| Status spellings (e.g. `noshow`, `No Show`, `canceled`) | 7 ignoring capitalization, 13 counting it |
| Blank providers | 18 |
| Missing fees | 20 |
| Dates stored as text in 3 different formats | many |
| Appointment dated before its booking date | 12 |

<img src="Images/readme_before_after.png" alt="Data flow: raw CSV to clean table, with a review table for flagged rows" height="250">

You can't trust a no-show rate from data like this, so it has to be cleaned first.

## What I did

<img src="Images/readme_pipeline.png" alt="Data flow: raw CSV to clean table, with a review table for flagged rows" height="250">

1. **Loaded** the CSV into a staging table with every column as text, so nothing is changed on import.
2. **Profiled** the problems (duplicates, spellings, blanks) before fixing anything.
3. **Cleaned** in one CTE chain:
   - `ROW_NUMBER()` to remove duplicates
   - `CASE` to standardize status and provider names
   - `TRY_CONVERT` with styles 23, 103, and 107 to parse the three date formats
   - A window function (`MAX() OVER (PARTITION BY Service)`) to fill missing fees with each service's standard fee
4. **Held back** bad rows in a review table instead of deleting them.
5. **Analyzed** no-show rate by weekday, provider, and month using `RANK()` and `LAG()`.

### Cleaning log

| Stage | Rows |
|---|---|
| Raw | 824 |
| After removing duplicates | 800 |
| Held for review (appointment before booking) | 12 |
| Clean | 788 (626 Completed, 94 No-Show, 68 Cancelled) |

## Findings (from the fictional sample data)

- Overall no-show rate: **13.1%** (no-shows / (completed + no-shows))
- Monday **18.4%** vs. Thursday **8.7%**
- Provider C about **7.1%** vs. Providers A and B about **15%**
- New patients **16.8%** vs. returning patients **10.9%**
- Revenue lost to no-shows: **$11,625**

These come from invented data with patterns built in, so they show the method, not real-world results.

## Dashboard

The cleaned table feeds a one-page Excel dashboard with five KPI cards, a weekday-by-time heatmap, four charts, and slicers.

<img src="Images/dashboard_overview.png" alt="Dashboard" height="250"> <img src="Images/dashboard_charts.png" alt="Dashboard" height="250">

*The Excel workbook itself is not included in this repository.*

## Repository contents

```
sql/clinic_sql_cleaning.sql          full script, run step by step
data/clinic_appointments_messy.csv   raw export (824 rows, fictional)
data/clinic_appointments_clean.csv   reference clean version (fictional)
images/                              screenshots of results
```

## How to run it

1. Install SQL Server (Express or Developer) and SQL Server Management Studio.
2. Connect to the **Database Engine** and open a new query window.
3. Run Step 0 of the script to create the database and staging table.
4. Load `clinic_appointments_messy.csv` into `dbo.Appt_Raw` (all columns as text), for example with `BULK INSERT`, using the path on your machine.
5. Run the remaining steps and compare each result with the `EXPECTED` comments.

Tested on SQL Server with Management Studio. Requires SQL Server 2017 or later.

## Assumptions

- Missing fees are filled with the standard fee for the service.
- Blank providers are labelled `Unassigned`.
- Rows where the appointment date is before the booking date are held for review, not deleted.
- Cancelled appointments are excluded from the no-show denominator.

## Skills shown

T-SQL, SQL Server, CTEs, window functions (`ROW_NUMBER`, `RANK`, `LAG`), data cleaning, data validation, Excel pivot tables and slicers, data visualization.

## About this project

Built by Simranjeet Kour. I ran, checked, and verified the queries and the dashboard myself.

Contact: https://www.linkedin.com/in/simranjeet-kour-447936187/
