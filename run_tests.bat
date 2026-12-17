@echo off
rem Runs every test suite and the seed check. Set PERL to the Perl executable (default: perl on PATH).
rem Each suite runs on a throwaway database in the temp folder; no demo data is touched.
setlocal
if "%PERL%"=="" set PERL=perl
set FAILED=0
cd /d "%~dp0"
for %%T in (t\business.t t\areas.t t\scope.t t\extended.t t\modules.t t\wiring.t t\risk_customer.t t\detail.t t\edit_search.t t\operations.t t\admin_ops.t t\complaints_recon.t t\integrity_search.t t\diary_exports.t t\worksheet_audit.t t\approval_renewal.t t\bordereau_ageing.t t\ledger.t t\producers.t t\accumulation.t t\tax.t t\schedule.t t\noclaims.t t\privacy.t t\import.t t\claim_sla.t t\segments.t t\wording.t t\adjuster.t t\calendar.t t\fees.t t\survey.t t\shortrate.t t\limits.t t\planguard.t t\consent.t t\invitation.t t\checklist.t t\lapse_job.t t\allocation.t t\premium_check.t t\glossary2.t t\summary2.t) do (
  echo === %%T
  "%PERL%" %%T
  if errorlevel 1 set FAILED=1
)
echo === t\acceptance.pl
set PIMS_DEMO_PASSWORD=Demo-Pass-2005!
"%PERL%" t\acceptance.pl
if errorlevel 1 set FAILED=1
if "%FAILED%"=="0" (echo ALL SUITES PASSED) else (echo ONE OR MORE SUITES FAILED & exit /b 1)
