insert into iam.permissions(code,module,description) values
('tenant.read','platform','Read tenant workspace'),('tenant.manage','platform','Manage tenant configuration'),
('users.read','iam','Read tenant users'),('users.manage','iam','Invite and manage tenant users'),('roles.manage','iam','Manage role assignments'),
('hr.employee.read','hr','Read employee records'),('hr.employee.manage','hr','Manage employee records'),('hr.contract.read','hr','Read employee contracts'),('hr.contract.manage','hr','Manage employee contracts'),('hr.leave.request','hr','Submit leave requests'),('hr.leave.approve','hr','Approve leave requests'),
('payroll.read','payroll','Read payroll data'),('payroll.manage','payroll','Prepare payroll'),('payroll.approve','payroll','Approve payroll'),
('finance.read','finance','Read finance data'),('finance.manage','finance','Manage finance data'),('finance.post','finance','Post accounting entries'),
('procurement.read','procurement','Read procurement data'),('procurement.manage','procurement','Manage procurement'),('procurement.approve','procurement','Approve purchase orders and supplier invoices'),
('documents.read','documents','Read documents'),('documents.manage','documents','Manage documents and OCR'),
('workflow.read','workflow','Read workflows'),('workflow.manage','workflow','Manage workflows and approvals'),
('ai.read','ai','Read AI usage and executions'),('ai.manage','ai','Configure agents and tools'),('ai.approve','ai','Approve sensitive AI actions'),
('crm.manage','crm','Manage CRM'),('inventory.manage','inventory','Manage inventory'),('projects.manage','projects','Manage projects'),
('audit.read','audit','Read audit events')
on conflict(code) do nothing;

insert into iam.role_permissions(role_id,permission_id)
select r.id,p.id from iam.roles r join iam.permissions p on
 (r.code='platform_admin')
 or (r.code='tenant_admin' and p.code not in ('audit.read'))
 or (r.code='manager' and p.code in ('tenant.read','users.read','hr.employee.read','hr.leave.request','hr.leave.approve','finance.read','procurement.read','procurement.approve','documents.read','documents.manage','workflow.read','workflow.manage','crm.manage','inventory.manage','projects.manage','ai.read'))
 or (r.code='hr_manager' and p.code like 'hr.%' or r.code='hr_manager' and p.code like 'payroll.%')
 or (r.code='accountant' and p.code like 'finance.%' or r.code='accountant' and p.code like 'procurement.%' or r.code='accountant' and p.code like 'payroll.%')
 or (r.code='employee' and p.code in ('tenant.read','hr.employee.read','hr.leave.request','documents.read','workflow.read'))
 or (r.code='tenant_user' and p.code in ('tenant.read','documents.read','workflow.read'))
on conflict do nothing;

create or replace function private.can_access_employee_data(p_tenant_id uuid,p_employee_id uuid)
returns boolean language sql stable security definer set search_path=''
as $$
 select exists(
  select 1 from hr.employees e
  where e.tenant_id=p_tenant_id and e.id=p_employee_id
    and (e.user_id=(select auth.uid()) or private.has_tenant_role(p_tenant_id,array['tenant_admin','platform_admin','hr_manager']))
 )
$$;
revoke all on function private.can_access_employee_data(uuid,uuid) from public;
grant execute on function private.can_access_employee_data(uuid,uuid) to authenticated;

create policy payslip_employee_scope on payroll.payslips as restrictive for select to authenticated
using(private.can_access_employee_data(tenant_id,employee_id));
create policy compensation_employee_scope on hr.compensation_history as restrictive for select to authenticated
using(private.can_access_employee_data(tenant_id,employee_id));
create policy contract_employee_scope on hr.employee_contracts as restrictive for select to authenticated
using(private.can_access_employee_data(tenant_id,employee_id));

create index if not exists idx_permissions_module on iam.permissions(module,code);
create index if not exists idx_role_permissions_permission on iam.role_permissions(permission_id,role_id);
