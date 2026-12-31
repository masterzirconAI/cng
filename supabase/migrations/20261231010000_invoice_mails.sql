-- Quotes, invoices, credit notes and reminders sent to the customer by e-mail.
-- The worker sends what is queued here, with the PDF. Each company writes its own texts and chooses its reminders.

insert into core.setting_definitions (key, scope, section, position, label, help, kind, default_value, minimum, maximum) values
  ('billing.auto_reminders', 'tenant', 'Facturation', 1, 'Relancer les clients automatiquement', 'Seulement pour les factures qui arrivent en retard après l''activation. Les textes et les délais se règlent dans Finance, E-mails.', 'boolean', 'false', null, null),
  ('billing.copy_to_company', 'tenant', 'Facturation', 2, 'Recevoir une copie de chaque envoi', 'À l''e-mail de la société indiqué dans les paramètres de facturation.', 'boolean', 'false', null, null);

create table billing.mail_templates (
  tenant_id uuid not null references platform.tenants(id) on delete cascade,
  code text not null check (code in ('quote', 'invoice', 'credit_note', 'reminder_1', 'reminder_2', 'reminder_3')),
  subject text not null check (length(trim(subject)) between 1 and 200 and subject !~ '[\r\n]'),
  body text not null check (length(trim(body)) between 1 and 5000),
  days integer check (days between 1 and 365),  -- after the due date; null: this reminder is not used
  updated_by uuid references auth.users(id) on delete set null,
  updated_at timestamptz not null default now(),
  primary key (tenant_id, code),
  check (days is null or code like 'reminder%')
);
create index idx_mail_templates_author on billing.mail_templates (updated_by);

create table billing.mailings (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null,
  document_id uuid not null,
  level smallint not null default 0 check (level between 0 and 3),  -- 0: the document itself, then the reminders
  recipient text not null check (length(recipient) <= 254 and recipient ~ '^[^@\s,;<>]+@[^@\s,;<>]+\.[^@\s,;<>]+$'),
  subject text not null check (length(trim(subject)) between 1 and 200 and subject !~ '[\r\n]'),
  body text not null check (length(trim(body)) between 1 and 5000),
  status text not null default 'queued' check (status in ('queued', 'sending', 'sent', 'failed', 'cancelled')),
  attempts smallint not null default 0,
  next_at timestamptz not null default now(),
  created_by uuid references auth.users(id) on delete set null,  -- null: automatic
  created_at timestamptz not null default now(),
  sent_at timestamptz,
  foreign key (tenant_id, document_id) references billing.documents (tenant_id, id) on delete cascade
);
create index idx_mailings_document on billing.mailings (tenant_id, document_id, created_at);
create index idx_mailings_author on billing.mailings (created_by);
create index idx_mailings_queue on billing.mailings (next_at) where status in ('queued', 'sending');
create unique index one_waiting_mailing on billing.mailings (document_id, level) where status in ('queued', 'sending');

-- Invoices under discussion: no automatic reminder.
create table billing.reminder_holds (
  document_id uuid primary key,
  tenant_id uuid not null,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  foreign key (tenant_id, document_id) references billing.documents (tenant_id, id) on delete cascade
);
create index idx_reminder_holds_document on billing.reminder_holds (tenant_id, document_id);
create index idx_reminder_holds_author on billing.reminder_holds (created_by);

alter table billing.mail_templates enable row level security;
alter table billing.mailings enable row level security;
alter table billing.reminder_holds enable row level security;

create function billing.default_mail_templates() returns table (code text, subject text, body text, days integer)
language sql immutable set search_path = '' as $$
  values
    ('quote', 'Devis {numero}', E'Bonjour,\n\nVous trouverez en pièce jointe notre devis {numero}, d''un montant de {montant} TTC. Il est valable jusqu''au {echeance}.\n\nCordialement,\n{societe}', null::integer),
    ('invoice', 'Facture {numero}', E'Bonjour,\n\nVous trouverez en pièce jointe notre facture {numero}, d''un montant de {montant} TTC, à régler avant le {echeance}.\n\nCordialement,\n{societe}', null),
    ('credit_note', 'Avoir {numero}', E'Bonjour,\n\nVous trouverez en pièce jointe notre avoir {numero}, d''un montant de {montant} TTC.\n\nCordialement,\n{societe}', null),
    ('reminder_1', 'Rappel : facture {numero}', E'Bonjour,\n\nSauf erreur de notre part, il reste {reste} à régler sur la facture {numero}, arrivée à échéance le {echeance}. Vous la trouverez en pièce jointe.\n\nSi votre règlement est déjà parti, merci de ne pas tenir compte de ce message.\n\nCordialement,\n{societe}', 7),
    ('reminder_2', 'Deuxième rappel : facture {numero}', E'Bonjour,\n\nNotre facture {numero} est en retard de {retard} jours. Il reste {reste} à régler.\n\nMerci de procéder au règlement, ou de nous indiquer ce qui le bloque.\n\nCordialement,\n{societe}', 21),
    ('reminder_3', 'Dernier rappel : facture {numero}', E'Bonjour,\n\nMalgré nos rappels, il reste {reste} à régler sur la facture {numero}, échue le {echeance}.\n\nSans règlement sous huit jours, nous appliquerons les pénalités de retard indiquées sur la facture.\n\nCordialement,\n{societe}', 45)
$$;

create function private.mail_template(p_tenant uuid, p_code text) returns table (subject text, body text, days integer)
language sql stable set search_path = '' as $$
  select coalesce(t.subject, d.subject), coalesce(t.body, d.body), case when t.code is null then d.days else t.days end
  from billing.default_mail_templates() d left join billing.mail_templates t on t.tenant_id = p_tenant and t.code = d.code where d.code = p_code
$$;

create function private.fill_mail(p_text text, d billing.document_overview) returns text language sql stable set search_path = '' as $$
  select replace(replace(replace(replace(replace(replace(replace(p_text, '{numero}', d.number), '{montant}', private.euros(d.total_ttc)),
    '{reste}', private.euros(d.balance)), '{echeance}', coalesce(private.day(d.due_date), '')),
    '{retard}', greatest(billing.today() - d.due_date, 0)::text), '{client}', d.customer_name), '{societe}', d.seller ->> 'legal_name')
$$;

-- The next reminder of an unpaid invoice: its level and the day from which it can leave.
create function private.next_reminder(d billing.document_overview) returns table (level integer, due_on date)
language sql stable set search_path = '' as $$
  with last as (
    select m.level, (coalesce(m.sent_at, m.created_at) at time zone 'Europe/Paris')::date as sent_on from billing.mailings m
    where m.document_id = d.id and m.level > 0 and m.status in ('queued', 'sending', 'sent') order by m.level desc, m.created_at desc limit 1
  ), steps as (
    select n as level, t.days from generate_series(1, 3) n cross join lateral private.mail_template(d.tenant_id, 'reminder_' || n) t where t.days is not null
  )
  select s.level, case when l.level is null then d.due_date + s.days
      else l.sent_on + greatest(s.days - coalesce((select days from steps where steps.level = l.level), 0), 1) end
  from steps s left join last l on true where l.level is null or s.level > l.level order by s.level limit 1
$$;

create function private.mail_ready() returns void language plpgsql stable set search_path = '' as $$
begin
  if not private.setting_on(null, 'mail.enabled') then
    raise exception 'L''envoi d''e-mails n''est pas encore activé par CNG. Téléchargez le PDF pour l''envoyer vous-même.';
  end if;
end $$;

-- Templates ------------------------------------------------------------------------------------

create function billing.list_mail_templates(p_tenant uuid, p_actor uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  if not private.has_permission_somewhere(p_tenant, p_actor, 'finance.read') then raise exception 'not_authorized' using errcode = '42501'; end if;
  return (select jsonb_agg(jsonb_build_object('code', d.code, 'subject', t.subject, 'body', t.body, 'days', t.days,
      'is_default', not exists (select 1 from billing.mail_templates x where x.tenant_id = p_tenant and x.code = d.code)) order by d.n)
    from (select *, row_number() over () as n from billing.default_mail_templates()) d cross join lateral private.mail_template(p_tenant, d.code) t);
end $$;

-- Without a subject: back to the text of CNG.
create function billing.save_mail_template(p_tenant uuid, p_actor uuid, p_code text, p_subject text, p_body text, p_days integer) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform private.require_right(p_tenant, p_actor, 'finance.manage', 'finance');
  if p_code not in (select code from billing.default_mail_templates()) then raise exception 'Modèle introuvable.' using errcode = 'P0002'; end if;
  if p_subject is null then
    delete from billing.mail_templates where tenant_id = p_tenant and code = p_code;
  else
    insert into billing.mail_templates (tenant_id, code, subject, body, days, updated_by)
    values (p_tenant, p_code, trim(p_subject), trim(p_body), case when p_code like 'reminder%' then p_days end, p_actor)
    on conflict (tenant_id, code) do update set subject = excluded.subject, body = excluded.body, days = excluded.days, updated_by = p_actor, updated_at = now();
    if (select bool_or(a.days >= b.days) from generate_series(1, 3) x cross join generate_series(1, 3) y
        cross join lateral private.mail_template(p_tenant, 'reminder_' || x) a cross join lateral private.mail_template(p_tenant, 'reminder_' || y) b where x < y) then
      raise exception 'Chaque rappel doit partir après le précédent.';
    end if;
  end if;
  perform private.log(p_tenant, p_actor, 'mail_template.saved', 'mail_template', null, jsonb_build_object('code', p_code));
end $$;

-- One document ---------------------------------------------------------------------------------

-- What was sent, and the message proposed for the next one.
create function billing.document_mails(p_tenant uuid, p_actor uuid, p_id uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare d billing.document_overview; v_level integer; v_day date;
begin
  select * into d from billing.document_overview where tenant_id = p_tenant and id = p_id;
  if d.id is null or not private.has_permission(p_tenant, p_actor, 'finance.read', d.entity_id) then raise exception 'Document introuvable.' using errcode = 'P0002'; end if;
  if d.kind = 'invoice' and d.balance > 0 then select level, due_on into v_level, v_day from private.next_reminder(d); end if;
  return jsonb_build_object(
    'enabled', private.setting_on(null, 'mail.enabled'),
    'recipient', (select email from billing.customers where id = d.customer_id),
    'items', coalesce((select jsonb_agg(jsonb_build_object('id', m.id, 'level', m.level, 'recipient', m.recipient, 'subject', m.subject, 'status', m.status,
        'automatic', m.created_by is null, 'created_at', m.created_at, 'sent_at', m.sent_at) order by m.created_at desc) from billing.mailings m where m.document_id = p_id), '[]'),
    'message', case when d.status <> 'draft' then (select jsonb_build_object('subject', private.fill_mail(t.subject, d), 'body', private.fill_mail(t.body, d)) from private.mail_template(p_tenant, d.kind) t) end,
    'held', exists (select 1 from billing.reminder_holds h where h.document_id = p_id),
    'reminder', case when v_level is not null and d.due_date < billing.today() then (select jsonb_build_object('level', v_level, 'due_on', v_day,
        'automatic', private.setting_on(p_tenant, 'billing.auto_reminders'), 'subject', private.fill_mail(t.subject, d), 'body', private.fill_mail(t.body, d))
      from private.mail_template(p_tenant, 'reminder_' || v_level) t) end);
end $$;

create function billing.send_document(p_tenant uuid, p_actor uuid, p_id uuid, p_level integer, p_recipient text, p_subject text, p_body text) returns uuid
language plpgsql security definer set search_path = '' as $$
declare d billing.documents; v_id uuid;
begin
  d := billing.lock_document(p_tenant, p_actor, p_id);
  if d.status = 'draft' then raise exception 'Émettez le document avant de l''envoyer.'; end if;
  perform private.mail_ready();
  if p_level > 0 and not exists (select 1 from billing.document_overview where id = p_id and payment_status = 'overdue') then
    raise exception 'Cette facture n''est pas en retard de paiement.';
  end if;
  if exists (select 1 from billing.mailings where document_id = p_id and level = p_level and status in ('queued', 'sending')) then
    raise exception 'Un envoi est déjà en cours pour ce document.';
  end if;
  if (select count(*) from billing.mailings where tenant_id = p_tenant and created_at > now() - interval '1 day') >= 500 then
    raise exception 'La limite de 500 envois par jour est atteinte.';
  end if;
  insert into billing.mailings (tenant_id, document_id, level, recipient, subject, body, created_by)
  values (p_tenant, p_id, p_level, trim(p_recipient), trim(p_subject), trim(p_body), p_actor) returning id into v_id;
  perform private.log(p_tenant, p_actor, case when p_level = 0 then 'document.mailed' else 'invoice.reminded' end, 'billing', p_id,
    jsonb_build_object('number', d.number, 'recipient', trim(p_recipient)) || case when p_level > 0 then jsonb_build_object('level', p_level) else '{}' end);
  return v_id;
end $$;

create function billing.hold_reminders(p_tenant uuid, p_actor uuid, p_id uuid, p_held boolean) returns void
language plpgsql security definer set search_path = '' as $$
declare d billing.documents;
begin
  d := billing.lock_document(p_tenant, p_actor, p_id);
  if d.kind <> 'invoice' or d.status <> 'issued' then raise exception 'Seule une facture émise peut être relancée.'; end if;
  if p_held then
    insert into billing.reminder_holds (document_id, tenant_id, created_by) values (p_id, p_tenant, p_actor) on conflict do nothing;
    update billing.mailings set status = 'cancelled' where document_id = p_id and level > 0 and status = 'queued';
  else delete from billing.reminder_holds where document_id = p_id; end if;
  perform private.log(p_tenant, p_actor, case when p_held then 'reminders.held' else 'reminders.resumed' end, 'billing', p_id, jsonb_build_object('number', d.number));
end $$;

-- Worker ---------------------------------------------------------------------------------------

-- Every hour. Nothing leaves at night, on Sundays or for an invoice that was already late when the company turned this on.
create function billing.run_reminders(p_now timestamptz default now()) returns integer
language plpgsql security definer set search_path = '' as $$
declare d billing.document_overview; v_level integer; v_day date; v_to text; v_count integer := 0; v_local timestamp := p_now at time zone 'Europe/Paris';
begin
  if not pg_try_advisory_xact_lock(hashtext('billing.run_reminders')) or not private.setting_on(null, 'mail.enabled')
    or extract(hour from v_local) not between 8 and 18 or extract(isodow from v_local) = 7 then return 0; end if;
  for d in
    select o.* from billing.document_overview o join platform.tenants t on t.id = o.tenant_id and t.status in ('trial', 'active')
    where o.payment_status = 'overdue' and private.setting_on(o.tenant_id, 'billing.auto_reminders') and private.tenant_has_feature(o.tenant_id, 'finance')
      and not exists (select 1 from billing.reminder_holds h where h.document_id = o.id)
  loop
    select level, due_on into v_level, v_day from private.next_reminder(d);
    continue when v_level is null or v_day > v_local::date;
    -- The first reminder never concerns the past; the next ones follow a first one.
    continue when not exists (select 1 from billing.mailings where document_id = d.id and level > 0 and status in ('queued', 'sending', 'sent'))
      and v_day < (select (coalesce(max(updated_at) filter (where tenant_id is not null), max(updated_at)) at time zone 'Europe/Paris')::date
        from core.setting_values where key = 'billing.auto_reminders' and (tenant_id = d.tenant_id or tenant_id is null));
    select email into v_to from billing.customers where id = d.customer_id;
    if v_to !~ '^[^@\s,;<>]+@[^@\s,;<>]+\.[^@\s,;<>]+$' then
      perform private.notify_holders(d.tenant_id, 'finance.manage', d.entity_id, null, 'invoices', 'Relance impossible : ' || d.number, 'L''adresse e-mail de ' || d.customer_name || ' manque.', 'reminder_no_mail:' || d.id);
      continue;
    end if;
    insert into billing.mailings (tenant_id, document_id, level, recipient, subject, body)
    select d.tenant_id, d.id, v_level, v_to, left(private.fill_mail(t.subject, d), 200), left(private.fill_mail(t.body, d), 5000)
    from private.mail_template(d.tenant_id, 'reminder_' || v_level) t on conflict do nothing;
    if found then
      v_count := v_count + 1;
      perform private.log(d.tenant_id, null, 'invoice.reminded', 'billing', d.id, jsonb_build_object('number', d.number, 'recipient', v_to, 'level', v_level, 'automatic', true));
    end if;
  end loop;
  return v_count;
end $$;

create function billing.claim_mailing() returns jsonb language plpgsql security definer set search_path = '' as $$
declare m billing.mailings; d billing.document_overview;
begin
  loop
    select x.* into m from billing.mailings x where x.status in ('queued', 'sending') and x.next_at <= now() order by x.next_at limit 1 for update skip locked;
    if m.id is null then return null; end if;
    select * into d from billing.document_overview where id = m.document_id;
    if m.level > 0 and (d.payment_status is distinct from 'overdue' or (m.created_by is null and exists (select 1 from billing.reminder_holds where document_id = d.id))) then
      update billing.mailings set status = 'cancelled' where id = m.id;  -- paid in the meantime
    elsif m.attempts >= 5 then
      update billing.mailings set status = 'failed' where id = m.id;
      perform private.notify_holders(m.tenant_id, 'finance.manage', d.entity_id, null, case d.kind when 'quote' then 'quotes' else 'invoices' end, 'E-mail non envoyé : ' || d.number, 'Destinataire : ' || m.recipient, 'mailing_failed:' || m.id);
    else
      update billing.mailings set status = 'sending', attempts = attempts + 1, next_at = now() + make_interval(mins => 10 * (attempts + 1)) where id = m.id returning * into m;
      return jsonb_build_object('id', m.id, 'attempt', m.attempts, 'tenant_id', m.tenant_id, 'document_id', m.document_id, 'recipient', m.recipient, 'subject', m.subject, 'body', m.body,
        'sender', d.seller ->> 'legal_name', 'reply_to', (select email from billing.company_profiles where entity_id = d.entity_id), 'copy', private.setting_on(m.tenant_id, 'billing.copy_to_company'));
    end if;
  end loop;
end $$;

create function billing.finish_mailing(p_id uuid, p_attempt integer) returns void language sql security definer set search_path = '' as $$
  update billing.mailings set status = 'sent', sent_at = now() where id = p_id and attempts = p_attempt and status = 'sending'
$$;

do $$ declare f regprocedure; begin
  for f in select p.oid::regprocedure from pg_proc p where p.pronamespace = 'billing'::regnamespace and p.proname in ('default_mail_templates', 'list_mail_templates',
      'save_mail_template', 'document_mails', 'send_document', 'hold_reminders', 'run_reminders', 'claim_mailing', 'finish_mailing') loop
    execute format('revoke all on function %s from public, anon, authenticated', f);
    execute format('grant execute on function %s to service_role', f);
  end loop;
  for f in select p.oid::regprocedure from pg_proc p where p.pronamespace = 'private'::regnamespace and p.proname in ('mail_template', 'fill_mail', 'next_reminder', 'mail_ready') loop
    execute format('revoke all on function %s from public, anon, authenticated', f);
  end loop;
end $$;
