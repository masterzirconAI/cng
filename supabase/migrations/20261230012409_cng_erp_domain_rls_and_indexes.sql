do $$
declare r record;
begin
 for r in
  select * from (values
   ('hr','job_positions'),('hr','employee_contracts'),('hr','compensation_history'),
   ('payroll','pay_periods'),('payroll','pay_components'),('payroll','payslips'),('payroll','payslip_lines'),
   ('finance','fiscal_years'),('finance','journals'),('finance','journal_entries'),('finance','journal_lines'),('finance','payments'),
   ('procurement','supplier_invoices'),
   ('crm','contacts'),('crm','leads'),('crm','opportunities'),
   ('inventory','products'),('inventory','warehouses'),('inventory','stock_balances'),('inventory','stock_movements'),
   ('projects','projects'),('projects','tasks'),
   ('documents','document_versions'),('documents','document_types'),('documents','ocr_jobs'),('documents','ocr_extractions'),
   ('workflow','steps'),('workflow','transitions'),('workflow','approval_requests'),
   ('ai','prompt_templates'),('ai','agent_tools'),('ai','agent_tool_permissions'),('ai','approval_requests'),('ai','usage_records'),('ai','budgets'),('ai','security_events')
  ) as v(schema_name,table_name)
 loop
  execute format('alter table %I.%I enable row level security',r.schema_name,r.table_name);
  execute format('create policy tenant_select on %I.%I for select to authenticated using(private.is_tenant_member(tenant_id))',r.schema_name,r.table_name);
  execute format('create policy tenant_insert on %I.%I for insert to authenticated with check(private.is_tenant_member(tenant_id) and private.has_tenant_role(tenant_id,array[''tenant_admin'',''manager'',''hr_manager'',''accountant'',''platform_admin'']))',r.schema_name,r.table_name);
  execute format('create policy tenant_update on %I.%I for update to authenticated using(private.is_tenant_member(tenant_id) and private.has_tenant_role(tenant_id,array[''tenant_admin'',''manager'',''hr_manager'',''accountant'',''platform_admin''])) with check(private.is_tenant_member(tenant_id))',r.schema_name,r.table_name);
  execute format('create policy tenant_delete on %I.%I for delete to authenticated using(private.has_tenant_role(tenant_id,array[''tenant_admin'',''platform_admin'']))',r.schema_name,r.table_name);
 end loop;
end $$;
grant usage on schema payroll,crm,inventory,projects to authenticated;
grant select,insert,update,delete on all tables in schema payroll,crm,inventory,projects to authenticated;
grant select,insert,update,delete on hr.job_positions,hr.employee_contracts,hr.compensation_history to authenticated;
grant select,insert,update,delete on finance.fiscal_years,finance.journals,finance.journal_entries,finance.journal_lines,finance.payments to authenticated;
grant select,insert,update,delete on procurement.supplier_invoices to authenticated;
grant select,insert,update,delete on documents.document_versions,documents.document_types,documents.ocr_jobs,documents.ocr_extractions to authenticated;
grant select,insert,update,delete on workflow.steps,workflow.transitions,workflow.approval_requests to authenticated;
grant select,insert,update,delete on ai.prompt_templates,ai.agent_tools,ai.agent_tool_permissions,ai.approval_requests,ai.usage_records,ai.budgets,ai.security_events to authenticated;
create index idx_hr_contract_employee on hr.employee_contracts(tenant_id,employee_id,start_date);
create index idx_hr_comp_employee_date on hr.compensation_history(tenant_id,employee_id,effective_from desc);
create index idx_pay_period_status on payroll.pay_periods(tenant_id,status,period_start);
create index idx_payslips_employee_period on payroll.payslips(tenant_id,employee_id,pay_period_id);
create index idx_journal_entries_date on finance.journal_entries(tenant_id,entry_date,status);
create index idx_journal_lines_entry on finance.journal_lines(tenant_id,journal_entry_id);
create index idx_payments_date_status on finance.payments(tenant_id,payment_date,status);
create index idx_supplier_invoices_status_due on procurement.supplier_invoices(tenant_id,status,due_date);
create index idx_crm_opportunities_stage on crm.opportunities(tenant_id,stage);
create index idx_inventory_stock_product on inventory.stock_balances(tenant_id,product_id,warehouse_id);
create index idx_inventory_movements_date on inventory.stock_movements(tenant_id,occurred_at desc);
create index idx_projects_tasks_status on projects.tasks(tenant_id,project_id,status);
create index idx_document_versions_document on documents.document_versions(tenant_id,document_id,version_number desc);
create index idx_ocr_jobs_status on documents.ocr_jobs(tenant_id,status,created_at);
create index idx_workflow_approval_status on workflow.approval_requests(tenant_id,decision);
create index idx_ai_usage_date on ai.usage_records(tenant_id,occurred_at desc);
create index idx_ai_approval_status on ai.approval_requests(tenant_id,status);
create index idx_ai_security_events_date on ai.security_events(tenant_id,occurred_at desc);
