capture log close
log using finalproject.log, replace

* Verify working directory is the repository root
capture confirm file "data/CPIAUCNS.csv"
if _rc != 0 {
    display as error "Open this .do file directly from the project folder, or use File -> Change Working Directory to select the repo root."
    exit 601
}

*Load in cpi data & clean, make all dollar amounts into 2023*
import delimited "data/CPIAUCNS.csv", clear

gen year_str = substr(observation_date, 1, 4)
destring year_str, gen(year)
drop year_str

gen cpi_mult_2023 = .
replace cpi_mult_2023 = 304.702 / cpiaucns if cpiaucns != . & year != .

tab year cpiaucns, m
compress
save cpi_2013_2023, replace

*Import states to region data and clean*
import delimited "data/states_by_region.csv", stringcols(2) clear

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

*Load in population estimates and clean*
*We don't actually need the population estimates if we're only replicating the parts of the paper that don't include this*
import delimited "data/population estimates by state and year - Long Form.csv", stringcols(1 3) clear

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

*Load in medicare data & use a for loop to clean and append the years on each other*
forvalues y = 2013/2023 {
    import delimited "data/Medicare_IP_Hospitals_by_Provider_and_Service_`y'.csv", case(preserve) stringcols(1 2 3) clear

    gen year = `y'

    replace DRG_Cd = strtrim(DRG_Cd)
    keep if DRG_Cd == "470"

    rename Rndrng_Prvdr_State_Abrvtn state_abbr_clean
    replace state_abbr_clean = strtrim(state_abbr_clean)

    destring Tot_Dschrgs Avg_Submtd_Cvrd_Chrg Avg_Tot_Pymt_Amt Avg_Mdcr_Pymt_Amt, replace force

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

*Merge everything together*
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

*Create the inflation-adjusted variables*
gen real_avg_mdcr_pmt = .
replace real_avg_mdcr_pmt = Avg_Mdcr_Pymt_Amt * cpi_mult_2023 if Avg_Mdcr_Pymt_Amt != . & cpi_mult_2023 != .

gen real_avg_submtd_chrg = .
replace real_avg_submtd_chrg = Avg_Submtd_Cvrd_Chrg * cpi_mult_2023 if Avg_Submtd_Cvrd_Chrg != . & cpi_mult_2023 != .

gen real_tot_mdcr_pmt = .
replace real_tot_mdcr_pmt = real_avg_mdcr_pmt * Tot_Dschrgs if real_avg_mdcr_pmt != . & Tot_Dschrgs != .

gen real_tot_submtd_chrg = .
replace real_tot_submtd_chrg = real_avg_submtd_chrg * Tot_Dschrgs if real_avg_submtd_chrg != . & Tot_Dschrgs != .

egen state_year_dschrgs = total(Tot_Dschrgs), by(state_abbr_clean year)

gen dschrg_rate_100k = .
replace dschrg_rate_100k = (state_year_dschrgs / pop_num) * 100000 if state_year_dschrgs != . & pop_num != . & pop_num > 0

egen state_year_real_mdcr = total(real_tot_mdcr_pmt), by(state_abbr_clean year)
gen state_wtd_real_mdcr = .
replace state_wtd_real_mdcr = state_year_real_mdcr / state_year_dschrgs if state_year_real_mdcr != . & state_year_dschrgs != . & state_year_dschrgs > 0

compress
save cms_drg470_analysis_ready, replace

label var Tot_Dschrgs "Total Surgeries"
label var real_tot_submtd_chrg "Total Charges"
label var real_tot_mdcr_pmt "Total Medicare Payments"
label var real_avg_submtd_chrg "Average Charge per procedure"
label var real_avg_mdcr_pmt "Average Medicare reimbursement per procedure"


*Summary table 1*
*tabstat Tot_Dschrgs real_tot_submtd_chrg real_tot_mdcr_pmt real_avg_submtd_chrg real_avg_mdcr_pmt, by(year) stat(sum mean sd) format(%15.2fc)*
*This is pretty accurate - there are some slight differences, I wonder if they excluded some rows or something*

*Re-read the data preparation section, realized they used a weighted mean with the total discharges*
tabstat Tot_Dschrgs real_tot_submtd_chrg real_tot_mdcr_pmt, by(year) stat(sum) format(%18.2fc)
tabstat real_avg_submtd_chrg real_avg_mdcr_pmt [aweight=Tot_Dschrgs], by(year) stat(mean) format(%18.2fc)

*This uses weights for st deviations, but apparently they only used weights for the means so I'm commenting it out*
*tabstat real_avg_submtd_chrg real_avg_mdcr_pmt [aweight=Tot_Dschrgs], by(year) stat(sd) format(%18.2fc)*

*This plus the two tabstats under the "Re-read..." comment combine to come very close to table 1 in the paper*
tabstat real_avg_submtd_chrg real_avg_mdcr_pmt, by(year) stat(sd) format(%18.2fc)


*Recreating the main regression -- "linear mixed-effects model with state-level random intercepts and discharge volume as analytic weights"
*"Model included fixed effects for year, region, and year-by-region interactions, thereby estimating both the overall annual rate of change and difference in slopes between regions*
*Outcome = Discharge-weighted annual changes in Medicare payment per discharge*

*This did 300 iterations before I stopped it, commenting it out*
*mixed real_avg_mdcr_pmt c.year i.region_num c.year#i.region_num [pw=Tot_Dschrgs] || state_name:*


*Centering year at 2013 to see if that speeds it up*
*gen year_c = year - 2013*
*mixed real_avg_mdcr_pmt c.year_c i.region_num c.year_c#i.region_num [pw=Tot_Dschrgs] || state_name:*
*Didn't work, still taking forever*

*trying to collapse this down to just one row per state-year*
save cms_drg470_analysis_ready_beforecollapse, replace
use cms_drg470_analysis_ready_beforecollapse, clear
collapse (sum) dschrgs=Tot_Dschrgs real_tot_pmt=real_tot_mdcr_pmt, by(state_abbr_clean year region_num)
gen pmt_avg = real_tot_pmt / dschrgs
save cms_drg470_analysis_collapsed, replace

*Running again with the new dataset*
use cms_drg470_analysis_collapsed
mixed pmt_avg c.year i.region_num c.year#i.region_num [pw=dschrgs] || state_abbr_clean:
*This has a "convergence not achieved" warning, but the coefficients match*
*Standard errors are wider because of STATAs robust standard errors*

*This reproduces table 4 but with larger standard errors*
*Run margins with dydx to calculate yearly change by region*
margins region_num, dydx(year)

*Replicating figure 3*
use cms_drg470_analysis_collapsed, clear

*Need a regression where year is not continuous to get the observed trend*
regress pmt_avg i.region_num##i.year [aw=dschrgs]
margins year#region_num

marginsplot, noci ///
    xlabel(2013(1)2023) ylabel(12000(500)18000, format(%9.0fc)) ///
    xtitle("Year") ytitle("Mean Medicare Reimbursement (2023 USD)") ///
    title("Regional Medicare Reimbursement Trends (DRG 470)") ///
    subtitle("Observed discharge-weighted means, 2013–2023")

* ==============================================================================
* Extension Part 1: Hospital-Panel Interrupted Time Series (shifts at 2018 and 2020)

* use saved hospital-level dataset prior to the state-year collapse
use cms_drg470_analysis_ready, clear

* Encode string hospital CCN and state abbreviation
encode Rndrng_Prvdr_CCN, gen(hosp_id)
encode state_abbr_clean, gen(state_id)

* Create centered year variable 
gen year_c = .
replace year_c = year - 2013 if year != .
tab year year_c, m

* Create binary policy interruption flag
gen post2018 = .
replace post2018 = 0 if year >= 2013 & year <= 2017
replace post2018 = 1 if year >= 2018 & year <= 2023
tab year post2018, m

gen post2020 = .
replace post2020 = 0 if year >= 2013 & year <= 2019
replace post2020 = 1 if year >= 2020 & year <= 2023
tab year post2020, m

* Hospital fixed-effects ITS (discharge-weighted, state-clustered SEs)
areg real_avg_mdcr_pmt year_c i.post2018 i.post2020 [aweight=Tot_Dschrgs], absorb(hosp_id) vce(cluster state_id)

* plot the ITS
margins, over(year)
marginsplot, xline(2018 2020, lpattern(dash)) ///
    ytitle("Predicted Real Medicare Payment (2023 $)") ///
    xtitle("Year") ///
    title("Within-Hospital DRG 470 Reimbursement ITS (2013–2023)")

* Unweighted hospital fixed-effects ITS
areg real_avg_mdcr_pmt year_c i.post2018 i.post2020, absorb(hosp_id) vce(cluster state_id)

* ==============================================================================
* Extension Part 2: Regional Divergence

* Set Midwest as reference region
tab region_num

* Hospital-FE ITS interacted with Census region (discharge-weighted, state-clustered)
areg real_avg_mdcr_pmt year_c i.region_num i.post2018 i.post2020 ///
    i.region_num#i.post2018 i.region_num#i.post2020 ///
    [aweight=Tot_Dschrgs], absorb(hosp_id) vce(cluster state_id)

* 2020 within-hospital shift for each region (post2018 was not significant)
margins region_num, dydx(post2020) noestimcheck

* Plot 2020 shift by region
marginsplot, yline(0, lpattern(dash)) ///
    ytitle("2020 Shift Relative to Trend ($/Discharge)") ///
    xtitle("US Census Region") ///
    title("Within-Hospital DRG 470 Shift Above/Below Trend After 2020")

save cms_drg470_its_ready, replace
	
log close


*AI disclosure: Gemini was used to explain the syntax for areg and additional margins arguments. It was also used to review the code for bugs and apply a relative working directory.
