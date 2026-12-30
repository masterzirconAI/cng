-- Notifications: what waits for a person, what was decided for them, and reminders of dates.
--
-- Triggers write them in the transaction of the change, so every way of making the change is covered.
-- Each person only reads their own. The worker sends by e-mail those that stay unread.

create table core.notifications (
  id bigint generated always as identity primary key,
  tenant_id uuid not null references platform.tenants(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  tab text not null,               -- the screen that deals with it
  title text not null,
  detail text not null default '',
  reminder_key text,               -- a reminder is given once
  created_at timestamptz not null default now(),
  read_at timestamptz,
  email_status text not null default 'pending' check (email_status in ('pending', 'sent', 'off', 'failed')),
  email_attempts smallint not null default 0,
  email_next_at timestamptz not null default now(),
  unique (tenant_id, user_id, reminder_key)
);
create index idx_notifications_user on core.notifications (user_id, tenant_id, id desc);
create index idx_notifications_email on core.notifications (email_next_at) where email_status = 'pending';

create table core.notification_settings (
  user_id uuid primary key references auth.users(id) on delete cascade,
  email boolean not null
);
alter table core.notifications enable row level security;
alter table core.notification_settings enable row level security;
revoke all on core.notifications, core.notification_settings from anon, authenticated;

create function private.notify(p_tenant uuid, p_user uuid, p_tab text, p_title text, p_detail text, p_key text default null) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if p_user is null or not private.is_active_member(p_tenant, p_user) or private.is_api_key(p_user) then return; end if;
  insert into core.notifications (tenant_id, user_id, tab, title, detail, reminder_key, email_status)
  values (p_tenant, p_user, p_tab, p_title, p_detail, p_key,
    case when (select email from core.notification_settings where user_id = p_user) is false then 'off' else 'pending' end)
  on conflict (tenant_id, user_id, reminder_key) do nothing;
end $$;

create function private.notify_holders(p_tenant uuid, p_permission text, p_entity uuid, p_except uuid, p_tab text, p_title text, p_detail text, p_key text default null) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform private.notify(p_tenant, m.user_id, p_tab, p_title, p_detail, p_key) from iam.tenant_memberships m
  where m.tenant_id = p_tenant and m.status = 'active' and m.user_id is distinct from p_except and private.has_permission(p_tenant, m.user_id, p_permission, p_entity);
end $$;

create function private.day(p_date date) returns text language sql immutable set search_path = '' as $$ select to_char(p_date, 'DD/MM/YYYY') $$;

-- The direct manager if they have an account, otherwise everyone who has the right.
create function private.notify_decider(p_tenant uuid, p_employee uuid, p_permission text, p_tab text, p_title text, p_detail text) returns void
language plpgsql security definer set search_path = '' as $$
declare e hr.employees; v_manager uuid;
begin
  select * into e from hr.employees where id = p_employee;
  select user_id into v_manager from hr.employees where id = e.manager_id;
  if v_manager is not null and private.is_active_member(p_tenant, v_manager) then
    perform private.notify(p_tenant, v_manager, p_tab, p_title, p_detail);
  else
    perform private.notify_holders(p_tenant, p_permission, e.entity_id, e.user_id, p_tab, p_title, p_detail);
  end if;
end $$;

-- Events -------------------------------------------------------------------------------------

create function private.on_leave_request() returns trigger language plpgsql security definer set search_path = '' as $$
declare e hr.employees; v_dates text := 'Du ' || private.day(new.start_date) || ' au ' || private.day(new.end_date);
begin
  if tg_op = 'UPDATE' and old.status = new.status then return null; end if;
  select * into e from hr.employees where id = new.employee_id;
  if new.status = 'submitted' then
    perform private.notify_decider(new.tenant_id, e.id, 'hr.leave.approve', 'leave', 'Congé à valider : ' || private.employee_name(e), v_dates);
  elsif new.status in ('approved', 'rejected') and new.decided_by is distinct from e.user_id then
    perform private.notify(new.tenant_id, e.user_id, 'leave', case new.status when 'approved' then 'Votre congé est accepté' else 'Votre congé est refusé' end,
      concat_ws('. ', v_dates, nullif(new.decision_comment, '')));
  end if;
  return null;
end $$;
create trigger notify after insert or update of status on hr.leave_requests for each row execute function private.on_leave_request();

create function private.on_timesheet() returns trigger language plpgsql security definer set search_path = '' as $$
declare e hr.employees; v_week text := 'Semaine du ' || private.day(new.period_start);
begin
  if tg_op = 'UPDATE' and old.status = new.status then return null; end if;
  select * into e from hr.employees where id = new.employee_id;
  if new.status = 'submitted' then
    perform private.notify_decider(new.tenant_id, e.id, 'hr.time.approve', 'time', 'Feuille de temps à valider : ' || private.employee_name(e), v_week);
  elsif new.status = 'rejected' then
    perform private.notify(new.tenant_id, e.user_id, 'time', 'Votre feuille de temps est à corriger', concat_ws('. ', v_week, nullif(new.decision_comment, '')));
  end if;
  return null;
end $$;
create trigger notify after insert or update of status on time_tracking.timesheets for each row execute function private.on_timesheet();

create function private.on_expense() returns trigger language plpgsql security definer set search_path = '' as $$
declare e hr.employees;
begin
  if tg_op = 'UPDATE' and old.status = new.status then return null; end if;
  select * into e from hr.employees where id = new.employee_id;
  if new.status = 'submitted' then
    perform private.notify_decider(new.tenant_id, e.id, 'finance.manage', 'expenses', 'Note de frais à valider : ' || private.employee_name(e), new.description);
  elsif new.status in ('approved', 'rejected', 'reimbursed') and (new.status = 'reimbursed' or new.decided_by is distinct from e.user_id) then
    perform private.notify(new.tenant_id, e.user_id, 'expenses', case new.status when 'approved' then 'Votre dépense est acceptée' when 'rejected' then 'Votre dépense est refusée'
      else 'Votre dépense est remboursée' end, concat_ws('. ', new.description, case new.status when 'rejected' then nullif(new.decision_comment, '') end));
  end if;
  return null;
end $$;
create trigger notify after insert or update of status on finance.expenses for each row execute function private.on_expense();

create function private.on_purchase_order() returns trigger language plpgsql security definer set search_path = '' as $$
declare v_supplier text := (select legal_name from procurement.suppliers where id = new.supplier_id);
begin
  if tg_op = 'UPDATE' and old.status = new.status then return null; end if;
  if new.status = 'submitted' then
    perform private.notify_holders(new.tenant_id, 'procurement.approve', new.entity_id, new.created_by, 'orders', 'Commande à valider : ' || new.order_number, v_supplier);
  elsif new.status in ('approved', 'rejected') and new.decided_by is distinct from new.created_by then
    perform private.notify(new.tenant_id, new.created_by, 'orders', 'Commande ' || new.order_number || case new.status when 'approved' then ' validée' else ' refusée' end,
      concat_ws('. ', v_supplier, nullif(new.decision_comment, '')));
  end if;
  return null;
end $$;
create trigger notify after insert or update of status on procurement.purchase_orders for each row execute function private.on_purchase_order();

create function private.on_supplier_invoice() returns trigger language plpgsql security definer set search_path = '' as $$
begin
  -- The author is written just after the first insertion.
  if new.status = 'received' and (old.status <> 'received' or old.created_by is null) then
    perform private.notify_holders(new.tenant_id, 'procurement.approve', new.entity_id, new.created_by, 'supplier_invoices', 'Facture fournisseur à valider : ' || new.supplier_invoice_number,
      (select legal_name from procurement.suppliers where id = new.supplier_id));
  end if;
  return null;
end $$;
create trigger notify after update of status on procurement.supplier_invoices for each row execute function private.on_supplier_invoice();

create function private.on_task() returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.assignee_user_id is null or new.status = 'done' or (tg_op = 'UPDATE' and old.assignee_user_id is not distinct from new.assignee_user_id) then return null; end if;
  perform private.notify(new.tenant_id, new.assignee_user_id, 'projects', 'Tâche confiée : ' || new.title,
    concat_ws('. ', (select name from projects.projects where id = new.project_id), 'Échéance le ' || private.day(new.due_at)));
  return null;
end $$;
create trigger notify after insert or update of assignee_user_id on projects.tasks for each row execute function private.on_task();

create function private.on_activity() returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.done_at is not null or new.assigned_to is not distinct from new.created_by or (tg_op = 'UPDATE' and old.assigned_to is not distinct from new.assigned_to) then return null; end if;
  perform private.notify(new.tenant_id, new.assigned_to, 'activities', 'Activité confiée : ' || new.subject, 'Prévue le ' || private.day(new.due_on));
  return null;
end $$;
create trigger notify after insert or update of assigned_to on crm.activities for each row execute function private.on_activity();

-- Reminders ----------------------------------------------------------------------------------

-- Run by the worker every hour. A date passed for more than a week gives nothing: the first run must not flood people.
create function core.run_reminders() returns integer
language plpgsql security definer set search_path = '' as $$
declare v_today date := billing.today(); v_before bigint; v_after bigint;
begin
  if not pg_try_advisory_xact_lock(hashtext('core.run_reminders')) then return 0; end if;
  select count(*) into v_before from core.notifications;
  perform private.notify_holders(d.tenant_id, 'finance.manage', d.entity_id, null, 'invoices', 'Facture en retard de paiement : ' || d.number,
      d.customer_name || '. Échéance le ' || private.day(d.due_date), 'invoice_overdue:' || d.id)
    from billing.document_overview d join platform.tenants t on t.id = d.tenant_id and t.status in ('trial', 'active')
    where d.payment_status = 'overdue' and d.due_date between v_today - 7 and v_today - 1;
  perform private.notify_holders(i.tenant_id, 'procurement.manage', i.entity_id, null, 'supplier_invoices', 'Facture fournisseur à payer : ' || i.supplier_invoice_number,
      s.legal_name || '. Échéance le ' || private.day(i.due_date), 'supplier_invoice_due:' || i.id || ':' || i.due_date)
    from procurement.supplier_invoices i join procurement.suppliers s on s.id = i.supplier_id join platform.tenants t on t.id = i.tenant_id and t.status in ('trial', 'active')
    where i.status = 'approved' and i.due_date between v_today - 7 and v_today + 3;
  perform private.notify_holders(c.tenant_id, 'hr.contract.manage', e.entity_id, null, 'contracts', 'Contrat qui se termine : ' || private.employee_name(e),
      'Le ' || private.day(c.end_date), 'contract_end:' || c.id || ':' || c.end_date)
    from hr.employee_contracts c join hr.employees e on e.id = c.employee_id join platform.tenants t on t.id = c.tenant_id and t.status in ('trial', 'active')
    where c.status = 'active' and c.end_date between v_today and v_today + 30;
  perform private.notify_holders(c.tenant_id, 'hr.contract.manage', e.entity_id, null, 'contracts', 'Fin de période d''essai : ' || private.employee_name(e),
      'Le ' || private.day(c.trial_end_date), 'trial_end:' || c.id || ':' || c.trial_end_date)
    from hr.employee_contracts c join hr.employees e on e.id = c.employee_id join platform.tenants t on t.id = c.tenant_id and t.status in ('trial', 'active')
    where c.status = 'active' and c.trial_end_date between v_today and v_today + 14;
  perform private.notify(k.tenant_id, k.assignee_user_id, 'projects', 'Tâche à finir : ' || k.title, p.name || '. Échéance le ' || private.day(k.due_at), 'task_due:' || k.id || ':' || k.due_at)
    from projects.tasks k join projects.projects p on p.id = k.project_id join platform.tenants t on t.id = k.tenant_id and t.status in ('trial', 'active')
    where k.status <> 'done' and p.status not in ('completed', 'cancelled') and k.due_at between v_today - 7 and v_today + 1;
  perform private.notify(a.tenant_id, a.assigned_to, 'activities', 'Activité prévue : ' || a.subject, 'Le ' || private.day(a.due_on), 'activity_due:' || a.id || ':' || a.due_on)
    from crm.activities a join platform.tenants t on t.id = a.tenant_id and t.status in ('trial', 'active')
    where a.done_at is null and a.due_on between v_today - 7 and v_today;
  select count(*) into v_after from core.notifications;
  delete from core.notifications where created_at < now() - interval '180 days';
  return v_after - v_before;
end $$;

-- Reading ------------------------------------------------------------------------------------

create function core.list_notifications(p_tenant uuid, p_actor uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.require_member(p_tenant, p_actor);
  return jsonb_build_object('email', coalesce((select email from core.notification_settings where user_id = p_actor), true),
    'unread', (select count(*) from core.notifications where tenant_id = p_tenant and user_id = p_actor and read_at is null),
    'items', (select coalesce(jsonb_agg(jsonb_build_object('id', id, 'tab', tab, 'title', title, 'detail', detail, 'created_at', created_at, 'read', read_at is not null) order by id desc), '[]')
      from (select * from core.notifications where tenant_id = p_tenant and user_id = p_actor order by id desc limit 100) x));
end $$;

-- p_ids null: all of them.
create function core.read_notifications(p_tenant uuid, p_actor uuid, p_ids bigint[]) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform private.require_member(p_tenant, p_actor);
  update core.notifications set read_at = now()
  where tenant_id = p_tenant and user_id = p_actor and read_at is null and (p_ids is null or id = any (p_ids));
end $$;

create function core.save_notification_settings(p_tenant uuid, p_actor uuid, p_email boolean) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform private.require_member(p_tenant, p_actor);
  insert into core.notification_settings (user_id, email) values (p_actor, p_email) on conflict (user_id) do update set email = excluded.email;
  if not p_email then update core.notifications set email_status = 'off' where user_id = p_actor and email_status = 'pending'; end if;
end $$;

-- E-mail -------------------------------------------------------------------------------------

-- What one person has not read after a few minutes, for a single message. Older than two days: too late to be useful.
create function core.claim_email(p_delay_minutes int default 5) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_user uuid; v_ids bigint[];
begin
  select n.user_id into v_user from core.notifications n
  where n.email_status = 'pending' and n.read_at is null and n.email_next_at <= now()
    and n.created_at between now() - interval '2 days' and now() - make_interval(mins => p_delay_minutes) and private.is_active_member(n.tenant_id, n.user_id)
  order by n.email_next_at limit 1 for update skip locked;
  if v_user is null then return null; end if;
  with taken as (
    select id from core.notifications where user_id = v_user and email_status = 'pending' and read_at is null and email_next_at <= now()
      and created_at > now() - interval '2 days' and private.is_active_member(tenant_id, user_id) order by id limit 50 for update skip locked
  ), marked as (
    update core.notifications n set email_attempts = n.email_attempts + 1, email_next_at = now() + make_interval(mins => 10 * (n.email_attempts + 1))
    from taken where n.id = taken.id returning n.id
  ) select array_agg(id) into v_ids from marked;
  return jsonb_build_object('ids', v_ids, 'email', (select email from auth.users where id = v_user),
    'items', (select jsonb_agg(jsonb_build_object('company', t.legal_name, 'title', n.title, 'detail', n.detail) order by t.legal_name, n.id)
      from core.notifications n join platform.tenants t on t.id = n.tenant_id where n.id = any (v_ids)));
end $$;

create function core.finish_email(p_ids bigint[], p_sent boolean) returns void
language sql security definer set search_path = '' as $$
  update core.notifications set email_status = case when p_sent then 'sent' when email_attempts >= 5 then 'failed' else 'pending' end
  where id = any (p_ids) and email_status = 'pending'
$$;

do $$ declare f regprocedure; begin
  for f in select p.oid::regprocedure from pg_proc p where p.pronamespace = 'core'::regnamespace and p.proname in ('run_reminders', 'list_notifications',
      'read_notifications', 'save_notification_settings', 'claim_email', 'finish_email') loop
    execute format('revoke all on function %s from public, anon, authenticated', f);
    execute format('grant execute on function %s to service_role', f);
  end loop;
  for f in select p.oid::regprocedure from pg_proc p where p.pronamespace = 'private'::regnamespace and p.proname in ('notify', 'notify_holders', 'notify_decider', 'day',
      'on_leave_request', 'on_timesheet', 'on_expense', 'on_purchase_order', 'on_supplier_invoice', 'on_task', 'on_activity') loop
    execute format('revoke all on function %s from public, anon, authenticated', f);
  end loop;
end $$;
