create extension if not exists pgcrypto;
create schema if not exists private;
create schema if not exists platform;
create schema if not exists iam;
create schema if not exists licensing;
create schema if not exists core;
create schema if not exists hr;
create schema if not exists time_tracking;
create schema if not exists finance;
create schema if not exists procurement;
create schema if not exists documents;
create schema if not exists workflow;
create schema if not exists ai;
create schema if not exists audit;

create type platform.tenant_status as enum ('trial','active','suspended','closed');
create type iam.membership_status as enum ('invited','active','suspended','revoked');
create type hr.employee_status as enum ('active','on_leave','inactive','terminated');
create type hr.leave_status as enum ('draft','submitted','approved','rejected','cancelled');
create type time_tracking.timesheet_status as enum ('draft','submitted','approved','rejected');
create type finance.invoice_status as enum ('draft','issued','partially_paid','paid','overdue','void');
create type documents.document_status as enum ('uploaded','processing','indexed','failed','archived');
create type workflow.instance_status as enum ('running','waiting','completed','cancelled','failed');
create type ai.run_status as enum ('queued','running','succeeded','failed','cancelled');

create table platform.tenants(id uuid primary key default gen_random_uuid(),legal_name text not null,display_name text not null,slug text not null unique,country_code char(2) not null default 'FR',currency_code char(3) not null default 'EUR',timezone text not null default 'Europe/Paris',status platform.tenant_status not null default 'trial',created_at timestamptz not null default now(),updated_at timestamptz not null default now());
create table platform.pilot_operators(user_id uuid primary key references auth.users(id) on delete cascade,is_active boolean not null default true,created_at timestamptz not null default now());
create table platform.tenant_settings(tenant_id uuid primary key references platform.tenants(id) on delete cascade,settings jsonb not null default '{}'::jsonb,updated_at timestamptz not null default now());

create table iam.profiles(user_id uuid primary key references auth.users(id) on delete cascade,full_name text,phone text,locale text not null default 'fr-FR',created_at timestamptz not null default now(),updated_at timestamptz not null default now());
create table iam.roles(id uuid primary key default gen_random_uuid(),code text not null unique,name text not null,description text,is_system boolean not null default true);
create table iam.permissions(id uuid primary key default gen_random_uuid(),code text not null unique,module text not null,description text);
create table iam.role_permissions(role_id uuid not null references iam.roles(id) on delete cascade,permission_id uuid not null references iam.permissions(id) on delete cascade,primary key(role_id,permission_id));
create table iam.tenant_memberships(id uuid primary key default gen_random_uuid(),tenant_id uuid not null references platform.tenants(id) on delete cascade,user_id uuid not null references auth.users(id) on delete cascade,role_id uuid references iam.roles(id),role_code text not null default 'tenant_user',status iam.membership_status not null default 'invited',created_at timestamptz not null default now(),unique(tenant_id,user_id));
create table iam.invitations(id uuid primary key default gen_random_uuid(),tenant_id uuid not null references platform.tenants(id) on delete cascade,email text not null,role_code text not null default 'tenant_user',invited_by uuid references auth.users(id),accepted_at timestamptz,expires_at timestamptz not null default now()+interval '7 days',created_at timestamptz not null default now(),unique(tenant_id,email));
create table licensing.packages(id uuid primary key default gen_random_uuid(),code text not null unique,name text not null,max_users integer not null check(max_users>0),feature_flags jsonb not null default '{}'::jsonb,is_active boolean not null default true,created_at timestamptz not null default now());
create table licensing.subscriptions(id uuid primary key default gen_random_uuid(),tenant_id uuid not null unique references platform.tenants(id) on delete cascade,package_id uuid not null references licensing.packages(id),status text not null default 'trialing' check(status in('trialing','active','past_due','cancelled','expired')),starts_at timestamptz not null default now(),ends_at timestamptz,created_at timestamptz not null default now());

create table core.departments(id uuid primary key default gen_random_uuid(),tenant_id uuid not null references platform.tenants(id) on delete cascade,code text not null,name text not null,parent_id uuid,created_at timestamptz not null default now(),unique(tenant_id,code),unique(tenant_id,id),foreign key(tenant_id,parent_id) references core.departments(tenant_id,id));
create table core.cost_centers(id uuid primary key default gen_random_uuid(),tenant_id uuid not null references platform.tenants(id) on delete cascade,code text not null,name text not null,unique(tenant_id,code),unique(tenant_id,id));
create table hr.employees(id uuid primary key default gen_random_uuid(),tenant_id uuid not null references platform.tenants(id) on delete cascade,user_id uuid references auth.users(id) on delete set null,employee_number text not null,first_name text not null,last_name text not null,email text,department_id uuid,manager_id uuid,job_title text,employment_type text not null default 'employee',status hr.employee_status not null default 'active',hire_date date,termination_date date,weekly_hours numeric(5,2) not null default 35 check(weekly_hours>0 and weekly_hours<=60),created_at timestamptz not null default now(),updated_at timestamptz not null default now(),unique(tenant_id,employee_number),unique(tenant_id,id),foreign key(tenant_id,department_id) references core.departments(tenant_id,id),foreign key(tenant_id,manager_id) references hr.employees(tenant_id,id));
create table hr.leave_types(id uuid primary key default gen_random_uuid(),tenant_id uuid not null references platform.tenants(id) on delete cascade,code text not null,name text not null,is_paid boolean not null default true,requires_approval boolean not null default true,unique(tenant_id,code),unique(tenant_id,id));
create table hr.leave_requests(id uuid primary key default gen_random_uuid(),tenant_id uuid not null references platform.tenants(id) on delete cascade,employee_id uuid not null,leave_type_id uuid not null,start_date date not null,end_date date not null,requested_days numeric(6,2) not null check(requested_days>0),reason text,status hr.leave_status not null default 'draft',approver_employee_id uuid,decided_at timestamptz,created_at timestamptz not null default now(),check(end_date>=start_date),foreign key(tenant_id,employee_id) references hr.employees(tenant_id,id),foreign key(tenant_id,leave_type_id) references hr.leave_types(tenant_id,id),foreign key(tenant_id,approver_employee_id) references hr.employees(tenant_id,id));
create table time_tracking.timesheets(id uuid primary key default gen_random_uuid(),tenant_id uuid not null references platform.tenants(id) on delete cascade,employee_id uuid not null,period_start date not null,period_end date not null,status time_tracking.timesheet_status not null default 'draft',submitted_at timestamptz,approved_by uuid,created_at timestamptz not null default now(),check(period_end>=period_start),unique(tenant_id,employee_id,period_start,period_end),unique(tenant_id,id),foreign key(tenant_id,employee_id) references hr.employees(tenant_id,id),foreign key(tenant_id,approved_by) references hr.employees(tenant_id,id));
create table time_tracking.time_entries(id uuid primary key default gen_random_uuid(),tenant_id uuid not null references platform.tenants(id) on delete cascade,timesheet_id uuid not null,work_date date not null,start_time time,end_time time,break_minutes integer not null default 0 check(break_minutes>=0),hours numeric(5,2) not null check(hours>0 and hours<=24),description text,cost_center_id uuid,created_at timestamptz not null default now(),foreign key(tenant_id,timesheet_id) references time_tracking.timesheets(tenant_id,id) on delete cascade,foreign key(tenant_id,cost_center_id) references core.cost_centers(tenant_id,id));

create table finance.accounts(id uuid primary key default gen_random_uuid(),tenant_id uuid not null references platform.tenants(id) on delete cascade,code text not null,name text not null,account_type text not null check(account_type in('asset','liability','equity','income','expense')),parent_id uuid,is_active boolean not null default true,unique(tenant_id,code),unique(tenant_id,id),foreign key(tenant_id,parent_id) references finance.accounts(tenant_id,id));
create table finance.customers(id uuid primary key default gen_random_uuid(),tenant_id uuid not null references platform.tenants(id) on delete cascade,code text not null,legal_name text not null,email text,vat_number text,country_code char(2) not null default 'FR',billing_address jsonb not null default '{}'::jsonb,is_active boolean not null default true,created_at timestamptz not null default now(),unique(tenant_id,code),unique(tenant_id,id));
create table finance.invoices(id uuid primary key default gen_random_uuid(),tenant_id uuid not null references platform.tenants(id) on delete cascade,invoice_number text not null,customer_id uuid not null,issue_date date not null,due_date date not null,currency_code char(3) not null default 'EUR',subtotal numeric(14,2) not null default 0,tax_total numeric(14,2) not null default 0,total numeric(14,2) not null default 0,amount_paid numeric(14,2) not null default 0,status finance.invoice_status not null default 'draft',notes text,created_at timestamptz not null default now(),updated_at timestamptz not null default now(),unique(tenant_id,invoice_number),unique(tenant_id,id),check(due_date>=issue_date),check(total>=0 and amount_paid>=0),foreign key(tenant_id,customer_id) references finance.customers(tenant_id,id));
create table finance.invoice_lines(id uuid primary key default gen_random_uuid(),tenant_id uuid not null references platform.tenants(id) on delete cascade,invoice_id uuid not null,description text not null,quantity numeric(12,3) not null default 1 check(quantity>0),unit_price numeric(14,2) not null default 0,tax_rate numeric(5,2) not null default 0 check(tax_rate>=0),line_total numeric(14,2) not null default 0,account_id uuid,foreign key(tenant_id,invoice_id) references finance.invoices(tenant_id,id) on delete cascade,foreign key(tenant_id,account_id) references finance.accounts(tenant_id,id));
create table procurement.suppliers(id uuid primary key default gen_random_uuid(),tenant_id uuid not null references platform.tenants(id) on delete cascade,code text not null,legal_name text not null,email text,vat_number text,country_code char(2) not null default 'FR',address jsonb not null default '{}'::jsonb,is_active boolean not null default true,created_at timestamptz not null default now(),unique(tenant_id,code),unique(tenant_id,id));
create table procurement.purchase_orders(id uuid primary key default gen_random_uuid(),tenant_id uuid not null references platform.tenants(id) on delete cascade,order_number text not null,supplier_id uuid not null,order_date date not null default current_date,expected_date date,currency_code char(3) not null default 'EUR',total numeric(14,2) not null default 0,status text not null default 'draft' check(status in('draft','submitted','approved','rejected','ordered','partially_received','received','cancelled')),created_by uuid references auth.users(id),created_at timestamptz not null default now(),unique(tenant_id,order_number),unique(tenant_id,id),foreign key(tenant_id,supplier_id) references procurement.suppliers(tenant_id,id));
create table procurement.purchase_order_lines(id uuid primary key default gen_random_uuid(),tenant_id uuid not null references platform.tenants(id) on delete cascade,purchase_order_id uuid not null,description text not null,quantity numeric(12,3) not null check(quantity>0),unit_price numeric(14,2) not null default 0,tax_rate numeric(5,2) not null default 0,foreign key(tenant_id,purchase_order_id) references procurement.purchase_orders(tenant_id,id) on delete cascade);
create table documents.records(id uuid primary key default gen_random_uuid(),tenant_id uuid not null references platform.tenants(id) on delete cascade,file_name text not null,storage_bucket text not null default 'tenant-documents',storage_path text not null,mime_type text,file_size bigint check(file_size is null or file_size>=0),checksum_sha256 text,status documents.document_status not null default 'uploaded',ocr_text text,extracted_metadata jsonb not null default '{}'::jsonb,uploaded_by uuid references auth.users(id),created_at timestamptz not null default now(),updated_at timestamptz not null default now(),unique(tenant_id,storage_path),unique(tenant_id,id));
create table finance.expenses(id uuid primary key default gen_random_uuid(),tenant_id uuid not null references platform.tenants(id) on delete cascade,employee_id uuid not null,expense_date date not null,category text not null,description text not null,amount numeric(14,2) not null check(amount>0),currency_code char(3) not null default 'EUR',receipt_document_id uuid,status text not null default 'submitted' check(status in('draft','submitted','approved','rejected','reimbursed')),approved_by uuid,created_at timestamptz not null default now(),foreign key(tenant_id,employee_id) references hr.employees(tenant_id,id),foreign key(tenant_id,receipt_document_id) references documents.records(tenant_id,id),foreign key(tenant_id,approved_by) references hr.employees(tenant_id,id));
create table documents.document_links(id uuid primary key default gen_random_uuid(),tenant_id uuid not null references platform.tenants(id) on delete cascade,document_id uuid not null,entity_type text not null,entity_id uuid not null,created_at timestamptz not null default now(),foreign key(tenant_id,document_id) references documents.records(tenant_id,id) on delete cascade);
create table workflow.definitions(id uuid primary key default gen_random_uuid(),tenant_id uuid not null references platform.tenants(id) on delete cascade,code text not null,name text not null,version integer not null default 1 check(version>0),definition jsonb not null,is_active boolean not null default true,created_at timestamptz not null default now(),unique(tenant_id,code,version),unique(tenant_id,id));
create table workflow.instances(id uuid primary key default gen_random_uuid(),tenant_id uuid not null references platform.tenants(id) on delete cascade,definition_id uuid not null,entity_type text not null,entity_id uuid,status workflow.instance_status not null default 'running',context jsonb not null default '{}'::jsonb,started_by uuid references auth.users(id),started_at timestamptz not null default now(),completed_at timestamptz,unique(tenant_id,id),foreign key(tenant_id,definition_id) references workflow.definitions(tenant_id,id));
create table workflow.tasks(id uuid primary key default gen_random_uuid(),tenant_id uuid not null references platform.tenants(id) on delete cascade,instance_id uuid not null,title text not null,description text,assigned_user_id uuid references auth.users(id),due_at timestamptz,completed_at timestamptz,status text not null default 'open' check(status in('open','in_progress','completed','cancelled')),created_at timestamptz not null default now(),foreign key(tenant_id,instance_id) references workflow.instances(tenant_id,id) on delete cascade);
create table ai.agents(id uuid primary key default gen_random_uuid(),tenant_id uuid not null references platform.tenants(id) on delete cascade,code text not null,name text not null,description text,provider text,model text,configuration jsonb not null default '{}'::jsonb,is_active boolean not null default false,created_at timestamptz not null default now(),unique(tenant_id,code),unique(tenant_id,id));
create table ai.runs(id uuid primary key default gen_random_uuid(),tenant_id uuid not null references platform.tenants(id) on delete cascade,agent_id uuid not null,requested_by uuid references auth.users(id),status ai.run_status not null default 'queued',input_summary text,output_summary text,input_tokens integer not null default 0,output_tokens integer not null default 0,estimated_cost numeric(14,6) not null default 0,error_code text,started_at timestamptz,completed_at timestamptz,created_at timestamptz not null default now(),foreign key(tenant_id,agent_id) references ai.agents(tenant_id,id));
create table audit.events(id bigint generated always as identity primary key,tenant_id uuid references platform.tenants(id) on delete cascade,actor_user_id uuid references auth.users(id) on delete set null,action text not null,resource_type text not null,resource_id text,metadata jsonb not null default '{}'::jsonb,occurred_at timestamptz not null default now());

insert into iam.roles(code,name,description) values('platform_admin','Platform administrator','Administration globale'),('tenant_admin','Tenant administrator','Administration organisation'),('manager','Manager','Validation et supervision'),('accountant','Accountant','Gestion finance'),('hr_manager','HR manager','Gestion RH'),('employee','Employee','Collaborateur'),('tenant_user','Tenant user','Utilisateur standard') on conflict(code) do nothing;
insert into licensing.packages(code,name,max_users,feature_flags) values('STARTER','Starter',10,'{"hr":true,"time_tracking":true,"documents":true,"ai_basic":true}'),('MEDIUM','Medium',50,'{"hr":true,"time_tracking":true,"finance":true,"procurement":true,"documents":true,"workflows":true,"ai":true}'),('ENTERPRISE','Enterprise',10000,'{"all_modules":true,"advanced_governance":true,"custom_integrations":true}') on conflict(code) do nothing;

create or replace function private.is_tenant_member(p_tenant_id uuid) returns boolean language sql stable security definer set search_path='' as $$ select exists(select 1 from iam.tenant_memberships m where m.tenant_id=p_tenant_id and m.user_id=(select auth.uid()) and m.status='active') $$;
revoke all on function private.is_tenant_member(uuid) from public; grant usage on schema private to authenticated; grant execute on function private.is_tenant_member(uuid) to authenticated;
create or replace function private.has_tenant_role(p_tenant_id uuid,p_roles text[]) returns boolean language sql stable security definer set search_path='' as $$ select exists(select 1 from iam.tenant_memberships m where m.tenant_id=p_tenant_id and m.user_id=(select auth.uid()) and m.status='active' and m.role_code=any(p_roles)) $$;
revoke all on function private.has_tenant_role(uuid,text[]) from public; grant execute on function private.has_tenant_role(uuid,text[]) to authenticated;

do $$
declare s text; t text;
begin
 for s,t in select * from (values
 ('platform','tenant_settings'),('iam','tenant_memberships'),('iam','invitations'),
 ('core','departments'),('core','cost_centers'),('hr','employees'),('hr','leave_types'),('hr','leave_requests'),
 ('time_tracking','timesheets'),('time_tracking','time_entries'),('finance','accounts'),('finance','customers'),('finance','invoices'),('finance','invoice_lines'),('finance','expenses'),
 ('procurement','suppliers'),('procurement','purchase_orders'),('procurement','purchase_order_lines'),('documents','records'),('documents','document_links'),
 ('workflow','definitions'),('workflow','instances'),('workflow','tasks'),('ai','agents'),('ai','runs'),('audit','events')
 ) x(schema_name,table_name)
 loop
  execute format('alter table %I.%I enable row level security',s,t);
  execute format('create policy tenant_select on %I.%I for select to authenticated using (private.is_tenant_member(tenant_id))',s,t);
  execute format('create policy tenant_insert on %I.%I for insert to authenticated with check (private.is_tenant_member(tenant_id) and private.has_tenant_role(tenant_id,array[''tenant_admin'',''manager'',''hr_manager'',''accountant'',''platform_admin'']))',s,t);
  execute format('create policy tenant_update on %I.%I for update to authenticated using (private.is_tenant_member(tenant_id) and private.has_tenant_role(tenant_id,array[''tenant_admin'',''manager'',''hr_manager'',''accountant'',''platform_admin''])) with check (private.is_tenant_member(tenant_id))',s,t);
  execute format('create policy tenant_delete on %I.%I for delete to authenticated using (private.has_tenant_role(tenant_id,array[''tenant_admin'',''platform_admin'']))',s,t);
 end loop;
end $$;

alter table platform.tenants enable row level security;
create policy tenants_member_read on platform.tenants for select to authenticated using(private.is_tenant_member(id));
create policy tenants_admin_update on platform.tenants for update to authenticated using(private.has_tenant_role(id,array['tenant_admin','platform_admin'])) with check(private.has_tenant_role(id,array['tenant_admin','platform_admin']));
alter table platform.pilot_operators enable row level security;
create policy pilot_operator_self_read on platform.pilot_operators for select to authenticated using(user_id=(select auth.uid()));
alter table iam.profiles enable row level security;
create policy profiles_self_read on iam.profiles for select to authenticated using(user_id=(select auth.uid()));
create policy profiles_self_update on iam.profiles for update to authenticated using(user_id=(select auth.uid())) with check(user_id=(select auth.uid()));
alter table iam.roles enable row level security; alter table iam.permissions enable row level security; alter table iam.role_permissions enable row level security;
create policy roles_read on iam.roles for select to authenticated using(true);
create policy permissions_read on iam.permissions for select to authenticated using(true);
create policy role_permissions_read on iam.role_permissions for select to authenticated using(true);
alter table licensing.packages enable row level security; create policy packages_read on licensing.packages for select to authenticated using(is_active);
alter table licensing.subscriptions enable row level security; create policy subscriptions_read on licensing.subscriptions for select to authenticated using(private.is_tenant_member(tenant_id));
create policy memberships_self_read on iam.tenant_memberships for select to authenticated using(user_id=(select auth.uid()));

grant usage on schema platform,iam,licensing,core,hr,time_tracking,finance,procurement,documents,workflow,ai,audit to authenticated;
grant select on all tables in schema iam,licensing to authenticated;
grant select,insert,update,delete on all tables in schema platform,core,hr,time_tracking,finance,procurement,documents,workflow,ai,audit to authenticated;
grant usage,select on all sequences in schema audit to authenticated;
create index idx_memberships_user_status on iam.tenant_memberships(user_id,status);
create index idx_employees_tenant_status on hr.employees(tenant_id,status);
create index idx_leave_tenant_status_dates on hr.leave_requests(tenant_id,status,start_date,end_date);
create index idx_timesheets_tenant_period on time_tracking.timesheets(tenant_id,period_start,period_end);
create index idx_invoices_tenant_status_due on finance.invoices(tenant_id,status,due_date);
create index idx_expenses_tenant_status on finance.expenses(tenant_id,status,expense_date);
create index idx_purchase_orders_tenant_status on procurement.purchase_orders(tenant_id,status,order_date);
create index idx_documents_tenant_status on documents.records(tenant_id,status,created_at desc);
create index idx_document_ocr_search on documents.records using gin(to_tsvector('simple',coalesce(ocr_text,'')));
create index idx_workflow_tasks_tenant_status on workflow.tasks(tenant_id,status,due_at);
create index idx_ai_runs_tenant_created on ai.runs(tenant_id,created_at desc);
create index idx_audit_tenant_occurred on audit.events(tenant_id,occurred_at desc);
