-- Reports read the other modules. Each one follows the right that opens its data, entity by entity.

create schema reports;

-- Rows of a report, over the entities where the caller holds its right. The backend names and orders the columns.
create function reports.run(p_tenant uuid, p_actor uuid, p_report text, p_entity uuid, p_from date, p_to date) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare v_right text; v_in uuid[]; v_today date := billing.today(); r jsonb;
begin
  v_right := case
    when p_report in ('activity_by_month', 'sales_by_customer', 'receivables', 'expenses_by_employee') then 'finance.read'
    when p_report in ('purchases_by_supplier') then 'procurement.read'
    when p_report in ('headcount', 'absences', 'hours_by_employee') then 'hr.employee.manage'
    when p_report in ('sales_pipeline') then 'crm.read'
    when p_report in ('project_tracking') then 'projects.read'
    when p_report in ('stock_value') then 'inventory.read' end;
  if v_right is null then raise exception 'Rapport introuvable.' using errcode = 'P0002'; end if;
  if p_to < p_from then raise exception 'La fin précède le début.'; end if;
  if p_to > p_from + 1100 then raise exception 'La période ne peut pas dépasser trois ans.'; end if;
  v_in := array(select id from core.entities where tenant_id = p_tenant and (p_entity is null or id = p_entity) and private.has_permission(p_tenant, p_actor, v_right, id));
  if cardinality(v_in) = 0 then raise exception 'not_authorized' using errcode = '42501'; end if;

  if p_report = 'activity_by_month' then
    select jsonb_agg(to_jsonb(x) order by x.month) into r from (
      select to_char(m, 'YYYY-MM') as month,
        (select coalesce(sum(case kind when 'credit_note' then -total_ht else total_ht end), 0) from billing.documents d
          where d.tenant_id = p_tenant and entity_id = any (v_in) and status = 'issued' and kind in ('invoice', 'credit_note')
            and issue_date between greatest(m, p_from) and least(m + interval '1 month - 1 day', p_to)) as invoiced_ht,
        (select coalesce(sum(p.amount), 0) from billing.payments p join billing.documents d on d.id = p.invoice_id
          where p.tenant_id = p_tenant and d.entity_id = any (v_in) and p.voided_at is null and p.paid_on between greatest(m, p_from) and least(m + interval '1 month - 1 day', p_to)) as collected,
        (select coalesce(sum(total_ht), 0) from procurement.supplier_invoices i
          where i.tenant_id = p_tenant and i.entity_id = any (v_in) and i.status in ('approved', 'paid') and i.invoice_date between greatest(m, p_from) and least(m + interval '1 month - 1 day', p_to)) as purchases_ht,
        (select coalesce(sum(x.amount), 0) from finance.expenses x join hr.employees e on e.id = x.employee_id
          where x.tenant_id = p_tenant and e.entity_id = any (v_in) and x.status in ('approved', 'reimbursed') and x.expense_date between greatest(m, p_from) and least(m + interval '1 month - 1 day', p_to)) as expenses
      from generate_series(date_trunc('month', p_from::timestamp), p_to, interval '1 month') m) x;
  elsif p_report = 'sales_by_customer' then
    select jsonb_agg(to_jsonb(x) order by x.invoiced_ht desc, x.customer) into r from (
      select c.name as customer, count(*) filter (where d.kind = 'invoice') as invoices, sum(case d.kind when 'credit_note' then -d.total_ht else d.total_ht end) as invoiced_ht,
        sum(case d.kind when 'credit_note' then -d.total_ttc else d.total_ttc end) as invoiced_ttc
      from billing.documents d join billing.customers c on c.id = d.customer_id
      where d.tenant_id = p_tenant and d.entity_id = any (v_in) and d.status = 'issued' and d.kind in ('invoice', 'credit_note') and d.issue_date between p_from and p_to
      group by c.id, c.name) x;
  elsif p_report = 'receivables' then
    select jsonb_agg(to_jsonb(x) order by x.total desc, x.customer) into r from (
      select c.name as customer, coalesce(sum(balance) filter (where due_date >= v_today), 0) as not_due, coalesce(sum(balance) filter (where v_today - due_date between 1 and 30), 0) as late_30,
        coalesce(sum(balance) filter (where v_today - due_date between 31 and 60), 0) as late_60, coalesce(sum(balance) filter (where v_today - due_date > 60), 0) as late_more, sum(balance) as total
      from billing.document_overview d join billing.customers c on c.id = d.customer_id
      where d.tenant_id = p_tenant and d.entity_id = any (v_in) and d.kind = 'invoice' and d.status = 'issued' and d.balance > 0 group by c.id, c.name) x;
  elsif p_report = 'expenses_by_employee' then
    select jsonb_agg(to_jsonb(x) order by x.employee) into r from (
      select private.employee_name(e) as employee, count(*) as expenses, sum(x.amount) as amount, coalesce(sum(x.amount) filter (where x.status = 'approved'), 0) as to_reimburse
      from finance.expenses x join hr.employees e on e.id = x.employee_id
      where x.tenant_id = p_tenant and e.entity_id = any (v_in) and x.status in ('approved', 'reimbursed') and x.expense_date between p_from and p_to group by e.id, private.employee_name(e)) x;
  elsif p_report = 'purchases_by_supplier' then
    select jsonb_agg(to_jsonb(x) order by x.invoiced_ht desc, x.supplier) into r from (
      select s.legal_name as supplier, coalesce(o.ordered, 0) as ordered_ht, coalesce(i.invoiced, 0) as invoiced_ht, coalesce(i.to_pay, 0) as to_pay
      from procurement.suppliers s
      left join (select supplier_id, sum(total_ht) as ordered from procurement.purchase_orders
        where tenant_id = p_tenant and entity_id = any (v_in) and status in ('ordered', 'partially_received', 'received') and order_date between p_from and p_to group by supplier_id) o on o.supplier_id = s.id
      left join (select supplier_id, sum(total_ht) as invoiced, sum(total) filter (where status <> 'paid') as to_pay from procurement.supplier_invoices
        where tenant_id = p_tenant and entity_id = any (v_in) and status <> 'rejected' and invoice_date between p_from and p_to group by supplier_id) i on i.supplier_id = s.id
      where s.tenant_id = p_tenant and (o.supplier_id is not null or i.supplier_id is not null)) x;
  elsif p_report = 'headcount' then
    select jsonb_agg(to_jsonb(x) order by x.department nulls last) into r from (
      select d.name as department, count(*) as employees, sum(e.weekly_hours) as weekly_hours, round(sum(e.weekly_hours) / 35, 2) as full_time
      from hr.employees e left join core.departments d on d.id = e.department_id
      where e.tenant_id = p_tenant and e.entity_id = any (v_in) and e.status in ('active', 'on_leave') group by d.id, d.name) x;
  elsif p_report = 'absences' then
    -- A request belongs to the period of its first day.
    select jsonb_agg(to_jsonb(x) order by x.employee, x.type) into r from (
      select private.employee_name(e) as employee, t.name as type, count(*) as requests, sum(l.requested_days) as days
      from hr.leave_requests l join hr.employees e on e.id = l.employee_id join hr.leave_types t on t.id = l.leave_type_id
      where l.tenant_id = p_tenant and e.entity_id = any (v_in) and l.status = 'approved' and l.start_date between p_from and p_to group by e.id, private.employee_name(e), t.id, t.name) x;
  elsif p_report = 'hours_by_employee' then
    select jsonb_agg(to_jsonb(x) order by x.employee) into r from (
      select private.employee_name(e) as employee, sum(t.hours) as hours, coalesce(sum(t.hours) filter (where t.project_id is not null), 0) as project_hours
      from time_tracking.time_entries t join time_tracking.timesheets s on s.id = t.timesheet_id join hr.employees e on e.id = s.employee_id
      where t.tenant_id = p_tenant and e.entity_id = any (v_in) and s.status = 'approved' and t.work_date between p_from and p_to group by e.id, private.employee_name(e)) x;
  elsif p_report = 'sales_pipeline' then
    -- Open deals as they stand today; won and lost ones over the period.
    select jsonb_agg(to_jsonb(x) order by x.owner nulls last) into r from (
      select private.email_of(o.owner_user_id) as owner, count(*) filter (where o.closed_at is null) as open_deals, coalesce(sum(o.expected_value) filter (where o.closed_at is null), 0) as open_ht,
        coalesce(sum(round(o.expected_value * o.probability / 100, 2)) filter (where o.closed_at is null), 0) as probable_ht,
        coalesce(sum(o.expected_value) filter (where o.stage = 'won'), 0) as won_ht, coalesce(sum(o.expected_value) filter (where o.stage = 'lost'), 0) as lost_ht
      from crm.opportunities o where o.tenant_id = p_tenant and o.entity_id = any (v_in)
        and (o.closed_at is null or (o.closed_at at time zone 'Europe/Paris')::date between p_from and p_to) group by o.owner_user_id) x;
  elsif p_report = 'project_tracking' then
    select jsonb_agg(jsonb_build_object('project', j ->> 'code' || ' ' || (j ->> 'name'), 'customer', j -> 'customer', 'end_date', j -> 'end_date', 'tasks', j -> 'tasks', 'tasks_done', j -> 'tasks_done',
        'budget_hours', j -> 'budget_hours', 'hours', j -> 'hours') order by j ->> 'code') into r
      from projects.projects p cross join lateral private.project_json(p_actor, p) j
      where p.tenant_id = p_tenant and p.entity_id = any (v_in) and p.status in ('planned', 'active', 'on_hold');
  else
    select jsonb_agg(to_jsonb(x) order by x.warehouse) into r from (
      select w.name as warehouse, count(*) as items, sum(round(b.quantity_on_hand * b.average_cost, 2)) as value
      from inventory.stock_balances b join inventory.warehouses w on w.id = b.warehouse_id
      where b.tenant_id = p_tenant and w.entity_id = any (v_in) and b.quantity_on_hand > 0 group by w.id, w.name) x;
  end if;
  return coalesce(r, '[]');
end $$;

revoke all on all functions in schema reports from public, anon, authenticated;
grant usage on schema reports to service_role;
grant execute on all functions in schema reports to service_role;
