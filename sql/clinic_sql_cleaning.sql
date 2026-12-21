/* =====================================================================
   CLINIC APPOINTMENTS: SQL SERVER CLEANING PROJECT
   Input : clinic_appointments_messy.csv (824 rows, fictional data)
   Output: dbo.Appt_Clean (clean rows) and dbo.Appt_Review (rows held back)
   Needs : SQL Server 2017+ (uses TRY_CONVERT, CTEs, window functions)

   Assumptions:
   - Missing fees are filled with the standard fee for that service.
   - Blank providers are labelled 'Unassigned'.
   - Dates like 11/03/2025 are read as day/month/year.
   - Rows with an appointment before its booking date are held for review,
     not deleted.
   ===================================================================== */

/* ---------------------------------------------------------------------
   STEP 0: Create the database and a raw staging table
   Every column is text on purpose, so nothing is changed or lost on import.
   --------------------------------------------------------------------- */
IF DB_ID('ClinicLab') IS NULL CREATE DATABASE ClinicLab;
GO
USE ClinicLab;
GO

DROP TABLE IF EXISTS dbo.Appt_Raw;
CREATE TABLE dbo.Appt_Raw (
    AppointmentID   NVARCHAR(50) NULL,
    PatientID       NVARCHAR(50) NULL,
    BookingDate     NVARCHAR(50) NULL,
    AppointmentDate NVARCHAR(50) NULL,
    AppointmentTime NVARCHAR(50) NULL,
    Provider        NVARCHAR(50) NULL,
    Service         NVARCHAR(50) NULL,
    PatientType     NVARCHAR(50) NULL,
    BookingSource   NVARCHAR(50) NULL,
    Status          NVARCHAR(50) NULL,
    Fee             NVARCHAR(50) NULL
);

/* Load the CSV. Easiest way: right-click the ClinicLab database in SSMS,
   Tasks > Import Flat File, pick the CSV, and load it into dbo.Appt_Raw
   with EVERY column set to nvarchar(50).

   Or use BULK INSERT (the file must be readable by the SQL Server machine;
   change the path):*/

BULK INSERT dbo.Appt_Raw
FROM 'C:\data\clinic_appointments_messy.csv'      --Change to your file location
WITH (
    FORMAT = 'CSV',
    FIRSTROW = 2,
    FIELDTERMINATOR = ',',
    ROWTERMINATOR = '0x0a'
);

SELECT COUNT(*) AS RawRows FROM dbo.Appt_Raw;      -- EXPECTED: 824

/* ---------------------------------------------------------------------
   STEP 1: Profile the problems before fixing anything
   --------------------------------------------------------------------- */
-- 1a. Duplicate appointment IDs
SELECT AppointmentID, COUNT(*) AS Copies
FROM dbo.Appt_Raw
GROUP BY AppointmentID
HAVING COUNT(*) > 1;                                -- EXPECTED: 24 rows

-- 1b. Status spellings
SELECT Status, COUNT(*) AS Rows_
FROM dbo.Appt_Raw
GROUP BY Status
ORDER BY Status;                                    -- EXPECTED: 7 spellings

/*SQL Server groups text case-insensitively by default, 
so I used a case-sensitive collation to find all 13 raw spellings*/
SELECT Status COLLATE Latin1_General_CS_AS AS Status, COUNT(*) AS Rows_
FROM dbo.Appt_Raw
GROUP BY Status COLLATE Latin1_General_CS_AS
ORDER BY Status COLLATE Latin1_General_CS_AS;

-- 1c. Provider spellings and blanks
SELECT '[' + ISNULL(Provider, 'NULL') + ']' AS ProviderRaw, COUNT(*) AS Rows_
FROM dbo.Appt_Raw
GROUP BY Provider
ORDER BY ProviderRaw;

-- 1d. Missing fees
SELECT COUNT(*) AS MissingFee
FROM dbo.Appt_Raw
WHERE NULLIF(LTRIM(RTRIM(Fee)), '') IS NULL;       -- EXPECTED: 20 (before dedup)

/* ---------------------------------------------------------------------
   STEP 2: Deduplicate, standardize, and parse (one CTE chain)
   Results go into a temp table so we can split good and bad rows next.
   --------------------------------------------------------------------- */
DROP TABLE IF EXISTS #Std;

WITH Dedup AS (
    -- Keep one copy of each AppointmentID
    SELECT *,
           ROW_NUMBER() OVER (
               PARTITION BY AppointmentID
               ORDER BY (SELECT NULL)
           ) AS rn
    FROM dbo.Appt_Raw
),
Parsed AS (
    SELECT
        LTRIM(RTRIM(AppointmentID)) AS AppointmentID,
        LTRIM(RTRIM(PatientID))     AS PatientID,

        -- Dates arrive in 3 text formats: 2025-03-11 | 11/03/2025 | Mar 11, 2025
        COALESCE(TRY_CONVERT(date, LTRIM(RTRIM(BookingDate)), 23),
                 TRY_CONVERT(date, LTRIM(RTRIM(BookingDate)), 103),
                 TRY_CONVERT(date, LTRIM(RTRIM(BookingDate)), 107)) AS BookingDate,
        COALESCE(TRY_CONVERT(date, LTRIM(RTRIM(AppointmentDate)), 23),
                 TRY_CONVERT(date, LTRIM(RTRIM(AppointmentDate)), 103),
                 TRY_CONVERT(date, LTRIM(RTRIM(AppointmentDate)), 107)) AS AppointmentDate,

        TRY_CAST(LTRIM(RTRIM(AppointmentTime)) AS time(0)) AS AppointmentTime,

        -- Provider: strip spaces, uppercase, keep the last letter (A/B/C)
        CASE
            WHEN NULLIF(LTRIM(RTRIM(Provider)), '') IS NULL THEN 'Unassigned'
            ELSE 'Provider ' + RIGHT(UPPER(REPLACE(Provider, ' ', '')), 1)
        END AS Provider,

        LTRIM(RTRIM(Service))       AS Service,
        LTRIM(RTRIM(PatientType))   AS PatientType,
        LTRIM(RTRIM(BookingSource)) AS BookingSource,

        -- Status: uppercase and drop spaces/hyphens, then map to 3 clean values
        CASE UPPER(REPLACE(REPLACE(LTRIM(RTRIM(Status)), ' ', ''), '-', ''))
            WHEN 'NOSHOW'    THEN 'No-Show'
            WHEN 'COMPLETED' THEN 'Completed'
            WHEN 'COMPLETE'  THEN 'Completed'
            WHEN 'CANCELLED' THEN 'Cancelled'
            WHEN 'CANCELED'  THEN 'Cancelled'
            ELSE 'UNKNOWN'
        END AS Status,

        TRY_CAST(NULLIF(LTRIM(RTRIM(Fee)), '') AS decimal(10,2)) AS FeeRaw
    FROM Dedup
    WHERE rn = 1
),
Filled AS (
    SELECT *,
           -- Missing fee: use the standard fee for that service (assumption,
           -- documented in the write-up). MAX works because each service has one fee.
           COALESCE(FeeRaw, MAX(FeeRaw) OVER (PARTITION BY Service)) AS Fee,
           CASE WHEN FeeRaw IS NULL THEN 1 ELSE 0 END AS FeeWasFilled
    FROM Parsed
)
SELECT *,
       CASE
           WHEN BookingDate IS NULL OR AppointmentDate IS NULL THEN 'Unreadable date'
           WHEN AppointmentDate < BookingDate                  THEN 'Appointment before booking'
           WHEN Status = 'UNKNOWN'                             THEN 'Unknown status'
           ELSE NULL
       END AS IssueType
INTO #Std
FROM Filled;

SELECT COUNT(*) AS AfterDedup FROM #Std;            -- EXPECTED: 800

/* ---------------------------------------------------------------------
   STEP 3: Split into a clean table and a review table
   Bad rows are kept for a human to check, not silently deleted.
   --------------------------------------------------------------------- */
DROP TABLE IF EXISTS dbo.Appt_Clean;
DROP TABLE IF EXISTS dbo.Appt_Review;

SELECT AppointmentID, PatientID, BookingDate, AppointmentDate, AppointmentTime,
       Provider, Service, PatientType, BookingSource, Status, Fee, FeeWasFilled,
       DATEDIFF(day, BookingDate, AppointmentDate) AS LeadTimeDays
INTO dbo.Appt_Clean
FROM #Std
WHERE IssueType IS NULL;

SELECT AppointmentID, PatientID, BookingDate, AppointmentDate, Provider,
       Status, IssueType
INTO dbo.Appt_Review
FROM #Std
WHERE IssueType IS NOT NULL;

/* Cleaning log: this is the "Result" for the portfolio write-up */
SELECT
    (SELECT COUNT(*) FROM dbo.Appt_Raw)    AS RawRows,        -- 824
    (SELECT COUNT(*) FROM #Std)            AS AfterDedup,     -- 800
    (SELECT COUNT(*) FROM dbo.Appt_Review) AS HeldForReview,  -- 12
    (SELECT COUNT(*) FROM dbo.Appt_Clean)  AS CleanRows;      -- 788

-- Sanity checks
SELECT Status, COUNT(*) AS Rows_
FROM dbo.Appt_Clean GROUP BY Status;

-- EXPECTED: Completed 626, No-Show 94, Cancelled 68

SELECT Provider, COUNT(*) AS Rows_
FROM dbo.Appt_Clean GROUP BY Provider;

-- EXPECTED: Provider A/B/C plus 'Unassigned' (18 rows)

SELECT SUM(FeeWasFilled) AS FeesFilled FROM dbo.Appt_Clean;  -- EXPECTED: about 20

/* ---------------------------------------------------------------------
   STEP 4: Analysis queries (these feed the Excel dashboard)
   No-show rate = No-Shows / (Completed + No-Shows)
   --------------------------------------------------------------------- */

-- 4a. Overall no-show rate and revenue lost
SELECT
    CAST(100.0 * SUM(CASE WHEN Status = 'No-Show' THEN 1 ELSE 0 END)
         / NULLIF(SUM(CASE WHEN Status IN ('Completed','No-Show') THEN 1 ELSE 0 END), 0)
         AS decimal(5,1)) AS NoShowRatePct,                
    SUM(CASE WHEN Status = 'No-Show' THEN Fee ELSE 0 END) AS RevenueLost
FROM dbo.Appt_Clean;

-- 4b. No-show rate by weekday (Monday should be highest, Thursday lowest)
SELECT
    DATENAME(weekday, AppointmentDate) AS Weekday_,
    CAST(100.0 * SUM(CASE WHEN Status = 'No-Show' THEN 1 ELSE 0 END)
         / NULLIF(SUM(CASE WHEN Status IN ('Completed','No-Show') THEN 1 ELSE 0 END), 0)
         AS decimal(5,1)) AS NoShowRatePct
FROM dbo.Appt_Clean
GROUP BY DATENAME(weekday, AppointmentDate),
         DATEDIFF(day, '19000101', AppointmentDate) % 7
ORDER BY DATEDIFF(day, '19000101', AppointmentDate) % 7;

-- EXPECTED: Monday about 18.4, Thursday about 8.7

-- 4c. Provider ranking by no-show rate (RANK window function)
WITH ByProvider AS (
    SELECT Provider,
           COUNT(*) AS Appts,
           CAST(100.0 * SUM(CASE WHEN Status = 'No-Show' THEN 1 ELSE 0 END)
                / NULLIF(SUM(CASE WHEN Status IN ('Completed','No-Show') THEN 1 ELSE 0 END), 0)
                AS decimal(5,1)) AS NoShowRatePct
    FROM dbo.Appt_Clean
    WHERE Provider <> 'Unassigned'
    GROUP BY Provider
)
SELECT Provider, Appts, NoShowRatePct,
       RANK() OVER (ORDER BY NoShowRatePct ASC) AS RankLowestNoShow
FROM ByProvider;

-- EXPECTED: Provider C is lowest, at roughly 7%

-- 4d. Days since each patient's previous visit (LAG)
SELECT PatientID, AppointmentDate, Status,
       LAG(AppointmentDate) OVER (PARTITION BY PatientID ORDER BY AppointmentDate, AppointmentTime) AS PrevVisit,
       DATEDIFF(day,
                LAG(AppointmentDate) OVER (PARTITION BY PatientID ORDER BY AppointmentDate, AppointmentTime),
                AppointmentDate) AS DaysSincePrev
FROM dbo.Appt_Clean
ORDER BY PatientID, AppointmentDate;

-- 4e. Monthly no-show rate and month-over-month change (LAG)
WITH Monthly AS (
    SELECT DATEFROMPARTS(YEAR(AppointmentDate), MONTH(AppointmentDate), 1) AS MonthStart,
           CAST(100.0 * SUM(CASE WHEN Status = 'No-Show' THEN 1 ELSE 0 END)
                / NULLIF(SUM(CASE WHEN Status IN ('Completed','No-Show') THEN 1 ELSE 0 END), 0)
                AS decimal(5,1)) AS NoShowRatePct
    FROM dbo.Appt_Clean
    GROUP BY DATEFROMPARTS(YEAR(AppointmentDate), MONTH(AppointmentDate), 1)
)
SELECT MonthStart, NoShowRatePct,
       NoShowRatePct - LAG(NoShowRatePct) OVER (ORDER BY MonthStart) AS ChangeVsPrevMonth
FROM Monthly
ORDER BY MonthStart;

/* ---------------------------------------------------------------------
   STEP 5: Look at the rows held back for review
   --------------------------------------------------------------------- */
SELECT * FROM dbo.Appt_Review ORDER BY IssueType, AppointmentID;                -- EXPECTED: 12 rows

/* ---------------------------------------------------------------------
   STEP 6: Export for the Excel dashboard
   Results grid > right-click > Copy with Headers > paste into Excel
--------------------------------------------------------------------- */

SELECT AppointmentID, PatientID, BookingDate, AppointmentDate, AppointmentTime,
       Provider, Service, PatientType, BookingSource, Status, Fee, LeadTimeDays,
       DATENAME(weekday, AppointmentDate)  AS Weekday_,
       DATEPART(hour, AppointmentTime)     AS Hour_,
       DATEFROMPARTS(YEAR(AppointmentDate), MONTH(AppointmentDate), 1) AS MonthStart
FROM dbo.Appt_Clean
ORDER BY AppointmentDate, AppointmentTime;
