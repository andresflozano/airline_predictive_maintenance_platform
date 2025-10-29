# Airline SCM & Predictive Maintenance Platform

**Live Power BI Dashboard:** [Link to your published Power BI report]  
**Live UAT Feedback Form:** [Link to your live Google Form]

This repository contains the end-to-end data platform for an airline's Supply Chain Management (SCM) and Predictive Maintenance (MRO) operations. The project ingests synthetic sensor and inventory data, transforms it in Snowflake, runs a predictive ML model in Dataiku, governs the data with dbt, and serves insights via a Power BI dashboard.

---

## 1. Project Goal & Architecture

The goal is to build a production-grade analytics solution to optimize spare parts inventory (SCM) and predict aircraft component failures before they happen (MRO). This directly reduces aircraft-on-ground (AOG) time and saves millions in maintenance and inventory costs.

### Architecture

![Architecture Diagram](assets/architecture_diagram.png)

### Tech Stack

- **Data Generation:** Python (pandas, numpy)
- **Data Warehouse:** Snowflake (using Staging, Curated, and Analytics schemas)
- **ETL & ML:** Dataiku (Visual ML for predictive modeling)
- **Data Governance & Testing:** dbt (for data quality tests and documentation-as-code)
- **Business Intelligence:** Power BI (for MRO and SCM dashboards)
- **UAT / Business Feedback:** Google Forms & Google Sheets

---

## 2. Key Project Deliverables

### Deliverable 1: Power BI Dashboards

The final deliverable is an interactive two-page report for business users.

#### Page 1: MRO Operations Dashboard

- Shows a prioritized list of aircraft ranked by component failure probability.
- Allows an MRO manager to see which aircraft need immediate attention.
  ![MRO Dashboard](assets/powerbi_mro_dashboard.png)

#### Page 2: SCM Inventory Dashboard

- Drill-through from the MRO dashboard to see the real-time inventory status of a high-risk part.
- Links SCM data directly to operational risk.
  ![SCM Dashboard](assets/powerbi_scm_dashboard.png)

### Deliverable 2: Data Governance (dbt Docs)

Data assets are documented and tested using dbt. This provides a central catalog, business definitions, and data quality checks.

- Asset Catalog & Data Quality Rule:\*

* A dbt test ensures that `FAILURE_PROBABILITY` is always between 0 and 1.
  ![dbt Docs DQ Rule](assets/dbt_docs_dq_rule.png)

### Deliverable 3: Predictive ML Model (Dataiku)

A machine learning model (Random Forest) was trained in Dataiku to predict failures. It uses both sensor data (rolling averages) and SCM data (stock-on-hand) as features.

![Dataiku ML Flow](assets/dataiku_flow.png)

### Deliverable 4: UAT & Business Feedback Loop

A formal UAT process was designed to capture business user validation.

1. **UAT Test Plan:** A formal test matrix defines all test cases. [View Test Matrix here](uat/UAT_TEST_MATRIX.xlsx).
2. **UAT Feedback Form:** A Google Form is embedded in the dashboard for users to submit feedback. [Try the Live Form here](link-to-your-google-form).
3. **UAT Master Log:** A Google Sheet automatically logs all submissions, creating a single source of truth for the project team.

![UAT Process](assets/google_form_uat.png)
![UAT Log](assets/google_sheet_uat_log.png)

---

## 3. How to Run This Project

1. **Generate Data:** Run the Python script to generate raw CSVs.

   ```bash
   pip install pandas numpy
   python src/generate_airline_scm_data.py
   ```

2. **Set Up Snowflake:** Run the SQL script to create the database and tables.

   - [snowflake/01_setup_schemas_and_tables.sql](snowflake/01_setup_schemas_and_tables.sql)

3. **Run ETL/ML:** (Manual Step) Ingest raw data into Dataiku, build the flow, and run the ML model to populate the `ANALYTICS` tables in Snowflake.
4. **Run Governance Checks:**

   ```bash
   cd emirates_project_dbt
   dbt deps
   dbt test
   dbt docs generate
   dbt docs serve
   ```

5. **View Dashboard:** Open the `bi/airline_analytics.pbix` file in Power BI Desktop and refresh the data source with your Snowflake credentials.
