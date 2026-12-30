-- Settings: one catalogue of what can be changed from the screens, with its type and limits.
--
-- The Pilot sets the values of the platform. Those of scope 'tenant' can also be changed by each company,
-- for itself. A value that nobody changed follows the default below.

create table core.setting_definitions (
  key text primary key,
  scope text not null check (scope in ('platform', 'tenant')),
  section text not null,
  position smallint not null,
  label text not null,
  help text not null default '',
  kind text not null check (kind in ('boolean', 'integer', 'amount', 'text')),
  default_value jsonb not null,
  minimum numeric,
  maximum numeric
);
create table core.setting_values (
  tenant_id uuid references platform.tenants(id) on delete cascade,  -- null: the platform
  key text not null references core.setting_definitions(key) on delete cascade,
  value jsonb not null,
  updated_by uuid references auth.users(id) on delete set null,
  updated_at timestamptz not null default now(),
  unique nulls not distinct (tenant_id, key)
);
create index idx_setting_values_key on core.setting_values (key);
create index idx_setting_values_author on core.setting_values (updated_by);
alter table core.setting_definitions enable row level security;
alter table core.setting_values enable row level security;
revoke all on core.setting_definitions, core.setting_values from anon, authenticated;

insert into core.setting_definitions (key, scope, section, position, label, help, kind, default_value, minimum, maximum) values
  ('sharing.guests', 'tenant', 'Partage de documents', 1, 'Autoriser le partage avec des invités', 'Un invité lit un document par un lien, sans compte CNG.', 'boolean', 'true', null, null),
  ('sharing.max_days', 'tenant', 'Partage de documents', 2, 'Durée maximale d''un lien (jours)', '', 'integer', '30', 1, 365),
  ('sharing.code', 'tenant', 'Partage de documents', 3, 'Exiger un code en plus du lien', 'Le code se transmet par un autre moyen, par exemple le téléphone.', 'boolean', 'false', null, null),
  ('sharing.confidential', 'tenant', 'Partage de documents', 4, 'Autoriser le partage des documents confidentiels', '', 'boolean', 'false', null, null),
  ('sharing.download', 'tenant', 'Partage de documents', 5, 'Permettre d''autoriser le téléchargement', 'Sinon, un invité peut seulement lire le document à l''écran.', 'boolean', 'true', null, null),
  ('purchasing.approval_from', 'tenant', 'Achats', 1, 'Validation des commandes à partir de (€ HT)', 'En dessous, une commande envoyée est acceptée tout de suite.', 'amount', '0', 0, 1000000),
  ('expenses.receipt_required', 'tenant', 'Notes de frais', 1, 'Exiger un justificatif', '', 'boolean', 'false', null, null),
  ('expenses.receipt_from', 'tenant', 'Notes de frais', 2, 'À partir de quel montant (€ TTC)', '', 'amount', '0', 0, 1000000),
  ('expenses.max_age_days', 'tenant', 'Notes de frais', 3, 'Âge maximal d''une dépense (jours)', '', 'integer', '365', 7, 1095),
  ('reminders.contract_days', 'tenant', 'Rappels', 1, 'Prévenir avant la fin d''un contrat (jours)', '', 'integer', '30', 0, 180),
  ('reminders.trial_days', 'tenant', 'Rappels', 2, 'Prévenir avant la fin d''une période d''essai (jours)', '', 'integer', '14', 0, 90),
  ('reminders.supplier_days', 'tenant', 'Rappels', 3, 'Prévenir avant l''échéance d''une facture fournisseur (jours)', '', 'integer', '3', 0, 60),
  ('reminders.invoice_days', 'tenant', 'Rappels', 4, 'Prévenir après l''échéance d''une facture client (jours)', '', 'integer', '1', 1, 60),
  ('reminders.task_days', 'tenant', 'Rappels', 5, 'Prévenir avant l''échéance d''une tâche (jours)', '', 'integer', '1', 0, 30),
  ('api.max_key_days', 'tenant', 'API', 1, 'Durée maximale d''une clé d''API (jours)', '', 'integer', '366', 1, 366),
  ('api.max_keys', 'platform', 'API', 2, 'Clés actives par entreprise', '', 'integer', '50', 0, 1000),
  ('api.requests_per_minute', 'platform', 'API', 3, 'Requêtes par minute et par compte', 'Compté par chaque programme d''API. Pris en compte en une minute.', 'integer', '600', 30, 100000),
  ('api.usage_days', 'platform', 'API', 4, 'Conservation des chiffres d''utilisation (jours)', '', 'integer', '90', 7, 730),
  ('documents.max_mb', 'platform', 'Documents', 1, 'Taille maximale d''un fichier (Mo)', '', 'integer', '25', 1, 25),
  ('mail.enabled', 'platform', 'E-mails', 1, 'Envoyer des e-mails', 'Il faut aussi remplir le serveur ci-dessous. Le mot de passe se place sur le serveur, dans SMTP_PASSWORD, jamais ici.', 'boolean', 'false', null, null),
  ('mail.host', 'platform', 'E-mails', 2, 'Serveur SMTP', '', 'text', '""', null, 200),
  ('mail.port', 'platform', 'E-mails', 3, 'Port', '', 'integer', '587', 1, 65535),
  ('mail.security', 'platform', 'E-mails', 4, 'Chiffrement', 'starttls, tls ou none', 'text', '"starttls"', null, 10),
  ('mail.user', 'platform', 'E-mails', 5, 'Identifiant', '', 'text', '""', null, 200),
  ('mail.from', 'platform', 'E-mails', 6, 'Expéditeur', 'Par exemple : CNG <notifications@exemple.fr>', 'text', '""', null, 200),
  ('mail.delay_minutes', 'platform', 'E-mails', 7, 'Attendre avant d''envoyer (minutes)', 'Une notification lue entre-temps ne part pas.', 'integer', '5', 0, 1440);

create function private.setting(p_tenant uuid, p_key text) returns jsonb
language sql stable security definer set search_path = '' as $$
  select coalesce((select value from core.setting_values v where d.scope = 'tenant' and v.tenant_id = p_tenant and v.key = d.key),
    (select value from core.setting_values v where v.tenant_id is null and v.key = d.key), d.default_value)
  from core.setting_definitions d where d.key = p_key
$$;
create function private.setting_number(p_tenant uuid, p_key text) returns numeric language sql stable set search_path = '' as $$ select private.setting(p_tenant, p_key)::numeric $$;
create function private.setting_on(p_tenant uuid, p_key text) returns boolean language sql stable set search_path = '' as $$ select private.setting(p_tenant, p_key)::boolean $$;

-- p_tenant null: the platform, for the Pilot.
create function private.check_settings_right(p_tenant uuid, p_actor uuid) returns void language plpgsql stable set search_path = '' as $$
begin
  if (p_tenant is null and not private.is_operator(p_actor)) or (p_tenant is not null and not private.has_permission(p_tenant, p_actor, 'tenant.manage')) then
    raise exception 'not_authorized' using errcode = '42501';
  end if;
end $$;

create function core.list_settings(p_tenant uuid, p_actor uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.check_settings_right(p_tenant, p_actor);
  return (select jsonb_agg(jsonb_build_object('key', d.key, 'section', d.section, 'label', d.label, 'help', d.help, 'kind', d.kind, 'scope', d.scope,
      'minimum', d.minimum, 'maximum', d.maximum, 'value', private.setting(p_tenant, d.key),
      'inherited', case when p_tenant is null then d.default_value else private.setting(null, d.key) end,
      'changed', exists (select 1 from core.setting_values v where v.tenant_id is not distinct from p_tenant and v.key = d.key)) order by d.section, d.position)
    from core.setting_definitions d where p_tenant is null or d.scope = 'tenant');
end $$;

-- p_value null: back to the inherited value.
create function core.save_setting(p_tenant uuid, p_actor uuid, p_key text, p_value jsonb) returns void
language plpgsql security definer set search_path = '' as $$
declare d core.setting_definitions; v_old jsonb;
begin
  perform private.check_settings_right(p_tenant, p_actor);
  select * into d from core.setting_definitions where key = p_key and (p_tenant is null or scope = 'tenant');
  if d.key is null then raise exception 'Réglage introuvable.' using errcode = 'P0002'; end if;
  v_old := private.setting(p_tenant, p_key);
  if p_value is null or p_value = 'null' then
    delete from core.setting_values where tenant_id is not distinct from p_tenant and key = p_key;
  else
    if jsonb_typeof(p_value) <> (case d.kind when 'boolean' then 'boolean' when 'text' then 'string' else 'number' end) then raise exception '« % » : valeur invalide.', d.label; end if;
    if d.kind in ('integer', 'amount') and (p_value::numeric not between d.minimum and d.maximum or p_value::numeric <> round(p_value::numeric, case d.kind when 'integer' then 0 else 2 end)) then
      raise exception '« % » : choisissez une valeur entre % et %.', d.label, d.minimum, d.maximum;
    end if;
    if d.kind = 'text' and (length(p_value #>> '{}') > d.maximum or p_value #>> '{}' ~ '[\n\r]') then raise exception '« % » : texte trop long ou invalide.', d.label; end if;
    if p_key = 'mail.security' and p_value #>> '{}' not in ('starttls', 'tls', 'none') then raise exception 'Le chiffrement est starttls, tls ou none.'; end if;
    insert into core.setting_values (tenant_id, key, value, updated_by) values (p_tenant, p_key, p_value, p_actor)
    on conflict (tenant_id, key) do update set value = excluded.value, updated_by = excluded.updated_by, updated_at = now();
  end if;
  insert into audit.events (tenant_id, actor_user_id, action, resource_type, resource_id, metadata)
  values (p_tenant, p_actor, 'setting.changed', 'setting', p_key, jsonb_build_object('name', d.label, 'value', private.setting(p_tenant, p_key), 'previous', v_old));
end $$;

-- For the backend itself.
create function core.platform_settings() returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_object_agg(key, private.setting(null, key)) from core.setting_definitions where scope = 'platform'
$$;

-- Packages -----------------------------------------------------------------------------------

create function licensing.list_packages(p_actor uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  if not private.is_operator(p_actor) then raise exception 'not_authorized' using errcode = '42501'; end if;
  return (select jsonb_agg(jsonb_build_object('id', p.id, 'code', p.code, 'name', p.name, 'max_users', p.max_users, 'is_active', p.is_active,
      'features', (select coalesce(jsonb_agg(f), '[]') from unnest(private.features()) f where (p.feature_flags ->> 'all_modules')::boolean or (p.feature_flags ->> f)::boolean),
      'tenants', (select count(*) from licensing.subscriptions s where s.package_id = p.id)) order by p.max_users, p.code) from licensing.packages p);
end $$;

create function private.features() returns text[] language sql immutable set search_path = '' as $$
  select array['finance', 'hr', 'time_tracking', 'payroll', 'procurement', 'inventory', 'crm', 'projects', 'documents', 'workflows', 'ai']
$$;

create function licensing.save_package(p_actor uuid, p_id uuid, p_code text, p_name text, p_max_users int, p_features text[], p_is_active boolean) returns uuid
language plpgsql security definer set search_path = '' as $$
declare v_id uuid := p_id; v_flags jsonb; v_used int;
begin
  if not private.is_operator(p_actor) then raise exception 'not_authorized' using errcode = '42501'; end if;
  if not p_features <@ private.features() then raise exception 'Module inconnu.'; end if;
  if exists (select 1 from licensing.packages where code = p_code and id is distinct from p_id) then raise exception 'Ce code est déjà utilisé.'; end if;
  -- Flags that are not modules stay as they are.
  select coalesce((select feature_flags from licensing.packages where id = p_id), '{}') - 'all_modules' - private.features() || coalesce(jsonb_object_agg(f, true), '{}')
    into v_flags from unnest(p_features) f;
  if p_id is null then
    insert into licensing.packages (code, name, max_users, feature_flags, is_active) values (p_code, p_name, p_max_users, v_flags, p_is_active) returning id into v_id;
  else
    select max(n) into v_used from (select count(*) as n from licensing.subscriptions s join iam.tenant_memberships m on m.tenant_id = s.tenant_id and m.status in ('invited', 'active')
      where s.package_id = p_id and not private.is_api_key(m.user_id) group by s.tenant_id) x;
    if p_max_users < v_used then raise exception 'Une entreprise de cette offre a déjà % utilisateurs.', v_used; end if;
    update licensing.packages set code = p_code, name = p_name, max_users = p_max_users, feature_flags = v_flags, is_active = p_is_active where id = p_id;
    if not found then raise exception 'Offre introuvable.' using errcode = 'P0002'; end if;
  end if;
  insert into audit.events (actor_user_id, action, resource_type, resource_id, metadata)
  values (p_actor, 'package.saved', 'package', v_id::text, jsonb_build_object('name', p_name, 'max_users', p_max_users, 'features', p_features));
  return v_id;
end $$;

-- Use of the settings ------------------------------------------------------------------------
create or replace function procurement.advance_order(p_tenant uuid, p_actor uuid, p_id uuid, p_action text) returns void
language plpgsql security definer set search_path = '' as $$
declare o procurement.purchase_orders := private.lock_order(p_tenant, p_actor, p_id); v_status text;
begin
  perform private.require_right(p_tenant, p_actor, 'procurement.manage', 'procurement', o.entity_id);
  v_status := case
    when p_action = 'submit' and o.status = 'draft' then 'submitted'
    when p_action = 'order' and o.status = 'approved' then 'ordered'
    when p_action = 'cancel' and o.status in ('draft', 'submitted', 'approved', 'rejected', 'ordered') then 'cancelled'
    when p_action = 'close' and o.status = 'partially_received' then 'received' end;
  -- Below the amount chosen by the company, nobody has to approve.
  if v_status = 'submitted' and o.total_ht < private.setting_number(p_tenant, 'purchasing.approval_from') then v_status := 'approved'; end if;
  if v_status is null then raise exception 'Cette action n''est pas possible dans l''état actuel de la commande.'; end if;
  update procurement.purchase_orders set status = v_status, ordered_at = case when p_action = 'order' then now() else ordered_at end where id = p_id;
  perform private.log(p_tenant, p_actor, 'purchase_order.' || case p_action when 'submit' then 'submitted' when 'order' then 'ordered' when 'cancel' then 'cancelled' else 'closed' end,
    'purchase_order', p_id, jsonb_build_object('number', o.order_number, 'amount', o.total));
end $$;

create or replace function hr.save_expense(p_tenant uuid, p_actor uuid, p_id uuid, p_date date, p_category text, p_description text, p_amount numeric, p_submit boolean)
returns uuid language plpgsql security definer set search_path = '' as $$
declare v_me uuid; v_id uuid := p_id; v_status text;
begin
  perform private.require_member(p_tenant, p_actor, 'finance');
  v_me := private.require_employee(p_tenant, p_actor);
  if p_date > billing.today() then raise exception 'La date de la dépense est dans le futur.'; end if;
  if p_id is null then
    insert into finance.expenses (tenant_id, employee_id, expense_date, category, description, amount, status)
    values (p_tenant, v_me, p_date, p_category, p_description, p_amount, 'draft') returning id into v_id;
  else
    select status into v_status from finance.expenses where tenant_id = p_tenant and employee_id = v_me and id = p_id for update;
    if v_status is null then raise exception 'Dépense introuvable.' using errcode = 'P0002'; end if;
    if v_status not in ('draft', 'rejected') then raise exception 'Cette dépense est déjà envoyée.'; end if;
  end if;
  if p_date < billing.today() - private.setting_number(p_tenant, 'expenses.max_age_days')::int then raise exception 'Cette dépense est trop ancienne.'; end if;
  if p_submit and private.setting_on(p_tenant, 'expenses.receipt_required') and p_amount >= private.setting_number(p_tenant, 'expenses.receipt_from')
    and not exists (select 1 from finance.expenses x join documents.records d on d.id = x.receipt_document_id and d.current_version > 0 where x.id = v_id) then
    raise exception 'Ajoutez le justificatif avant d''envoyer cette dépense.';
  end if;
  update finance.expenses set expense_date = p_date, category = p_category, description = p_description, amount = p_amount,
    status = case when p_submit then 'submitted' else 'draft' end where id = v_id;
  if p_submit then perform private.log(p_tenant, p_actor, 'expense.submitted', 'expense', v_id, jsonb_build_object('amount', p_amount)); end if;
  return v_id;
end $$;

create or replace function core.run_reminders() returns integer
language plpgsql security definer set search_path = '' as $$
declare v_today date := billing.today(); v_before bigint; v_after bigint;
begin
  if not pg_try_advisory_xact_lock(hashtext('core.run_reminders')) then return 0; end if;
  select count(*) into v_before from core.notifications;
  perform private.notify_holders(d.tenant_id, 'finance.manage', d.entity_id, null, 'invoices', 'Facture en retard de paiement : ' || d.number,
      d.customer_name || '. Échéance le ' || private.day(d.due_date), 'invoice_overdue:' || d.id)
    from billing.document_overview d join platform.tenants t on t.id = d.tenant_id and t.status in ('trial', 'active')
    cross join lateral (select private.setting_number(d.tenant_id, 'reminders.invoice_days')::int as days) x
    where d.payment_status = 'overdue' and d.due_date between v_today - 6 - x.days and v_today - x.days;
  perform private.notify_holders(i.tenant_id, 'procurement.manage', i.entity_id, null, 'supplier_invoices', 'Facture fournisseur à payer : ' || i.supplier_invoice_number,
      s.legal_name || '. Échéance le ' || private.day(i.due_date), 'supplier_invoice_due:' || i.id || ':' || i.due_date)
    from procurement.supplier_invoices i join procurement.suppliers s on s.id = i.supplier_id join platform.tenants t on t.id = i.tenant_id and t.status in ('trial', 'active')
    where i.status = 'approved' and i.due_date between v_today - 7 and v_today + private.setting_number(i.tenant_id, 'reminders.supplier_days')::int;
  perform private.notify_holders(c.tenant_id, 'hr.contract.manage', e.entity_id, null, 'contracts', 'Contrat qui se termine : ' || private.employee_name(e),
      'Le ' || private.day(c.end_date), 'contract_end:' || c.id || ':' || c.end_date)
    from hr.employee_contracts c join hr.employees e on e.id = c.employee_id join platform.tenants t on t.id = c.tenant_id and t.status in ('trial', 'active')
    where c.status = 'active' and c.end_date between v_today and v_today + private.setting_number(c.tenant_id, 'reminders.contract_days')::int;
  perform private.notify_holders(c.tenant_id, 'hr.contract.manage', e.entity_id, null, 'contracts', 'Fin de période d''essai : ' || private.employee_name(e),
      'Le ' || private.day(c.trial_end_date), 'trial_end:' || c.id || ':' || c.trial_end_date)
    from hr.employee_contracts c join hr.employees e on e.id = c.employee_id join platform.tenants t on t.id = c.tenant_id and t.status in ('trial', 'active')
    where c.status = 'active' and c.trial_end_date between v_today and v_today + private.setting_number(c.tenant_id, 'reminders.trial_days')::int;
  perform private.notify(k.tenant_id, k.assignee_user_id, 'projects', 'Tâche à finir : ' || k.title, p.name || '. Échéance le ' || private.day(k.due_at), 'task_due:' || k.id || ':' || k.due_at)
    from projects.tasks k join projects.projects p on p.id = k.project_id join platform.tenants t on t.id = k.tenant_id and t.status in ('trial', 'active')
    where k.status <> 'done' and p.status not in ('completed', 'cancelled') and k.due_at between v_today - 7 and v_today + private.setting_number(k.tenant_id, 'reminders.task_days')::int;
  perform private.notify(a.tenant_id, a.assigned_to, 'activities', 'Activité prévue : ' || a.subject, 'Le ' || private.day(a.due_on), 'activity_due:' || a.id || ':' || a.due_on)
    from crm.activities a join platform.tenants t on t.id = a.tenant_id and t.status in ('trial', 'active')
    where a.done_at is null and a.due_on between v_today - 7 and v_today;
  select count(*) into v_after from core.notifications;
  delete from core.notifications where created_at < now() - interval '180 days';
  return v_after - v_before;
end $$;

create or replace function iam.check_new_api_key(p_tenant uuid, p_actor uuid, p_name text, p_roles jsonb, p_expires_at timestamptz) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform private.lock_tenant(p_tenant, p_actor, 'users.manage');
  if not exists (select 1 from platform.tenants where id = p_tenant and status in ('trial', 'active')) then
    raise exception 'Cette entreprise n''est pas active.';
  end if;
  perform private.check_roles(p_tenant, p_actor, p_roles);
  if p_expires_at <= now() or p_expires_at > now() + make_interval(days => private.setting_number(p_tenant, 'api.max_key_days')::int, hours => 1) then
    raise exception 'Une clé dure % jours au maximum.', private.setting(p_tenant, 'api.max_key_days'); end if;
  if exists (select 1 from iam.api_keys where tenant_id = p_tenant and lower(name) = lower(p_name) and not private.key_is_over(user_id)) then
    raise exception 'Une clé active porte déjà ce nom.';
  end if;
  if (select count(*) from iam.api_keys where tenant_id = p_tenant and not private.key_is_over(user_id)) >= private.setting_number(null, 'api.max_keys') then
    raise exception 'Le nombre maximal de clés actives est atteint.';
  end if;
end $$;

create or replace function platform.record_usage(p_rows jsonb) returns void
language plpgsql security definer set search_path = '' as $$
begin
  insert into platform.api_usage as a (hour, tenant_id, user_id, method, route, status, requests, duration_ms)
  select date_trunc('hour', r.at), m.tenant_id, u.id, r.method, r.route, r.status, sum(r.requests), round(sum(r.duration_ms))
  from jsonb_to_recordset(p_rows) as r(at timestamptz, tenant_id uuid, user_id uuid, method text, route text, status smallint, requests int, duration_ms numeric)
  left join auth.users u on u.id = r.user_id
  -- A company only counts the calls of its members: a stranger trying its address does not add to its figures.
  left join iam.tenant_memberships m on m.tenant_id = r.tenant_id and m.user_id = r.user_id
  group by 1, 2, 3, 4, 5, 6
  on conflict (hour, tenant_id, user_id, method, route, status)
  do update set requests = a.requests + excluded.requests, duration_ms = a.duration_ms + excluded.duration_ms;
  delete from platform.api_usage where hour < now() - make_interval(days => private.setting_number(null, 'api.usage_days')::int);
end $$;

do $$ declare f regprocedure; begin
  for f in select p.oid::regprocedure from pg_proc p where (p.pronamespace = 'core'::regnamespace and p.proname in ('list_settings', 'save_setting', 'platform_settings'))
      or (p.pronamespace = 'licensing'::regnamespace and p.proname in ('list_packages', 'save_package')) loop
    execute format('revoke all on function %s from public, anon, authenticated', f);
    execute format('grant execute on function %s to service_role', f);
  end loop;
  for f in select p.oid::regprocedure from pg_proc p where p.pronamespace = 'private'::regnamespace
      and p.proname in ('setting', 'setting_number', 'setting_on', 'check_settings_right', 'features') loop
    execute format('revoke all on function %s from public, anon, authenticated', f);
  end loop;
end $$;
