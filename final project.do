********************************************************************************
* Data Assembly Using MSPH P8508 Style (No Scalars)
********************************************************************************

capture log close
log using finalproject.log, replace


cd "/Users/isaacsnow/STATA - Large-Scale Data"

*-------------------------------------------------------------------------------
* 1. Prepare CPI-U dataset (2013-2023) and rebase to 2023 dollars (304.702)
*-------------------------------------------------------------------------------
import delimited "CPIAUCNS.csv", clear

gen year_str = substr(observation_date, 1, 4)
destring year_str, gen(year)
drop year_str

gen cpi_mult_2023 = .
replace cpi_mult_2023 = 304.702 / cpiaucns if cpiaucns != . & year != .

tab year cpiaucns, m
compress
save cpi_2013_2023, replace

*-------------------------------------------------------------------------------
* 2. Prepare State-to-Region lookup dataset
*-------------------------------------------------------------------------------
import delimited "states_by_region.csv", stringcols(2) clear

rename state_abbr state_abbr_clean
replace state_abbr_clean = strtrim(state_abbr_clean)

gen keep_region = .
replace keep_region = 1 if region_name != "" & state_abbr_clean != ""
replace keep_region = 0 if region_name == "" | state_abbr_clean == ""
tab state_abbr_clean keep_region, m

keep if keep_region == 1
drop keep_region

encode region_name, gen(region_num)
tab state_abbr_clean region_num, m

compress
save states_region_clean, replace

*-------------------------------------------------------------------------------
* 3. Prepare State-by-Year Population dataset
*-------------------------------------------------------------------------------
import delimited "population estimates by state and year - Long Form.csv", ///
    stringcols(1 3) clear

rename state state_abbr_clean
replace state_abbr_clean = strtrim(state_abbr_clean)

replace population = subinstr(population, ",", "", .)
destring population, gen(pop_num) force
replace pop_num = . if pop_num <= 0

gen year_num = .
replace year_num = year if year != .
drop year
rename year_num year

tab year if pop_num == ., m
keep state_abbr_clean year pop_num
compress
save pop_state_year_clean, replace

*-------------------------------------------------------------------------------
* 4. Append 2013-2023 CMS Medicare Inpatient files (DRG 470)
*-------------------------------------------------------------------------------
forvalues y = 2013/2023 {
    import delimited "Medicare_IP_Hospitals_by_Provider_and_Service_`y'.csv", ///
        case(preserve) stringcols(1 2 3) clear

    gen year = `y'

    replace DRG_Cd = strtrim(DRG_Cd)
    keep if DRG_Cd == "470"

    rename Rndrng_Prvdr_State_Abrvtn state_abbr_clean
    replace state_abbr_clean = strtrim(state_abbr_clean)

    destring Tot_Dschrgs Avg_Submtd_Cvrd_Chrg Avg_Tot_Pymt_Amt Avg_Mdcr_Pymt_Amt, ///
        replace force

    compress
    save cms_drg470_`y', replace
}

use cms_drg470_2013, clear
forvalues y = 2014/2023 {
    append using cms_drg470_`y'
}

tab year, m
compress
save cms_drg470_13_23_appended, replace

*-------------------------------------------------------------------------------
* 5. Merge CPI-U, Region, and Population onto the Medicare dataset
*-------------------------------------------------------------------------------
use cms_drg470_13_23_appended, clear

merge m:1 year using cpi_2013_2023
tab year if _merge != 3, m
drop _merge

merge m:1 state_abbr_clean using states_region_clean
tab state_abbr_clean if _merge != 3, m
keep if _merge == 3
drop _merge

merge m:1 state_abbr_clean year using pop_state_year_clean
tab state_abbr_clean if _merge != 3, m
tab year if _merge != 3, m
drop _merge

*-------------------------------------------------------------------------------
* 6. Create inflation-adjusted variables and discharge rates
*-------------------------------------------------------------------------------
gen real_mdcr_pmt = .
replace real_mdcr_pmt = Avg_Mdcr_Pymt_Amt * cpi_mult_2023 ///
    if Avg_Mdcr_Pymt_Amt != . & cpi_mult_2023 != .

gen real_submtd_chrg = .
replace real_submtd_chrg = Avg_Submtd_Cvrd_Chrg * cpi_mult_2023 ///
    if Avg_Submtd_Cvrd_Chrg != . & cpi_mult_2023 != .

gen real_tot_mdcr_pmt = .
replace real_tot_mdcr_pmt = real_mdcr_pmt * Tot_Dschrgs ///
    if real_mdcr_pmt != . & Tot_Dschrgs != .

gen real_tot_submtd_chrg = .
replace real_tot_submtd_chrg = real_submtd_chrg * Tot_Dschrgs ///
    if real_submtd_chrg != . & Tot_Dschrgs != .

egen state_year_dschrgs = total(Tot_Dschrgs), by(state_abbr_clean year)

gen dschrg_rate_100k = .
replace dschrg_rate_100k = (state_year_dschrgs / pop_num) * 100000 ///
    if state_year_dschrgs != . & pop_num != . & pop_num > 0

egen state_year_real_mdcr = total(real_tot_mdcr_pmt), by(state_abbr_clean year)
gen state_wtd_real_mdcr = .
replace state_wtd_real_mdcr = state_year_real_mdcr / state_year_dschrgs ///
    if state_year_real_mdcr != . & state_year_dschrgs != . & state_year_dschrgs > 0

compress
save cms_drg470_analysis_ready, replace

log close
