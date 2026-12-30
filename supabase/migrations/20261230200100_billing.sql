-- Billing v1 (France): customers, products, quotes, invoices, credit notes and payments.
-- Documents, lines and payments are only written by the functions below, called by the backend.
-- They check the caller's role again, number documents without gaps, and freeze issued documents.
create schema if not exists billing;

create table billing.company_profiles (
  entity_id uuid primary key,
  tenant_id uuid not null references platform.tenants(id) on delete restrict,
  legal_name text not null check (length(trim(legal_name)) >= 2),
  legal_form text not null default '',
  share_capital text not null default '',
  siren text not null check (siren ~ '^[0-9]{9}$'),
  rcs text not null default '',
  vat_number text not null default '',
  address text not null check (trim(address) <> ''),
  postal_code text not null check (trim(postal_code) <> ''),
  city text not null check (trim(city) <> ''),
  country_code char(2) not null default 'FR',
  email text not null default '',
  phone text not null default '',
  iban text not null default '',
  vat_exempt boolean not null default false,
  vat_exempt_note text not null default 'TVA non applicable, art. 293 B du CGI',
  vat_on_debits boolean not null default false,
  payment_terms_days integer not null default 30 check (payment_terms_days between 0 and 60),
  late_penalty text not null default 'Taux de refinancement de la BCE majoré de 10 points',
  updated_at timestamptz not null default now(),
  foreign key (tenant_id, entity_id) references core.entities (tenant_id, id),
  check (vat_exempt or vat_number <> '')
);

create table billing.customers (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references platform.tenants(id) on delete restrict,
  kind text not null default 'company' check (kind in ('company', 'individual')),
  name text not null check (trim(name) <> ''),
  email text not null default '',
  phone text not null default '',
  siren text not null default '' check (siren = '' or siren ~ '^[0-9]{9}$'),
  vat_number text not null default '',
  address text not null default '',
  postal_code text not null default '',
  city text not null default '',
  country_code char(2) not null default 'FR',
  delivery_address text not null default '',
  payment_terms_days integer check (payment_terms_days between 0 and 60),
  archived boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (tenant_id, id)
);

create table billing.products (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references platform.tenants(id) on delete restrict,
  name text not null check (trim(name) <> ''),
  item_kind text not null default 'service' check (item_kind in ('goods', 'service')),
  unit text not null default 'unité',
  unit_price numeric(12,2) not null check (unit_price >= 0),
  vat_rate numeric(4,2) not null default 20 check (vat_rate in (0, 2.1, 5.5, 10, 20)),
  archived boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index on billing.products (tenant_id);

create table billing.counters (
  entity_id uuid not null references core.entities(id) on delete restrict,
  kind text not null,
  year integer not null,
  last_number integer not null,
  primary key (entity_id, kind, year)
);

create table billing.documents (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references platform.tenants(id) on delete restrict,
  entity_id uuid not null,              -- the legal entity that sells
  kind text not null check (kind in ('quote', 'invoice', 'credit_note')),
  status text not null default 'draft' check (status in ('draft', 'issued', 'accepted', 'refused')),
  number text,
  customer_id uuid not null,
  source_id uuid,                       -- the quote of an invoice, or the invoice of a credit note
  issue_date date,
  due_date date,                        -- payment due date, or end of validity of a quote
  service_date date,
  purchase_order text not null default '',
  vat_note text not null default '',
  notes text not null default '',
  total_ht numeric(14,2) not null default 0,
  total_vat numeric(14,2) not null default 0,
  total_ttc numeric(14,2) not null default 0,
  vat_breakdown jsonb not null default '[]',
  seller jsonb,                         -- copies taken when the document is issued
  customer jsonb,
  created_by uuid not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (tenant_id, id),
  unique (entity_id, kind, number),
  foreign key (tenant_id, entity_id) references core.entities (tenant_id, id),
  foreign key (tenant_id, customer_id) references billing.customers (tenant_id, id),
  foreign key (tenant_id, source_id) references billing.documents (tenant_id, id),
  check (status in ('draft', 'issued') or kind = 'quote'),
  check ((status = 'draft') = (number is null)),
  check (status = 'draft' or (issue_date is not null and seller is not null and customer is not null)),
  check (kind <> 'credit_note' or source_id is not null)
);
create unique index one_invoice_per_quote on billing.documents (source_id) where kind = 'invoice';
create index on billing.documents (tenant_id, kind, created_at desc);
create index on billing.documents (source_id);
create index on billing.documents (entity_id);

create table billing.document_lines (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null,
  document_id uuid not null,
  position integer not null,
  description text not null check (trim(description) <> ''),
  item_kind text not null default 'service' check (item_kind in ('goods', 'service')),
  quantity numeric(12,3) not null check (quantity > 0),
  unit text not null default 'unité',
  unit_price numeric(12,2) not null check (unit_price >= 0),
  discount_percent numeric(5,2) not null default 0 check (discount_percent between 0 and 100),
  vat_rate numeric(4,2) not null check (vat_rate in (0, 2.1, 5.5, 10, 20)),
  total_ht numeric(14,2) generated always as (round(quantity * unit_price * (1 - discount_percent / 100), 2)) stored,
  unique (document_id, position),
  foreign key (tenant_id, document_id) references billing.documents (tenant_id, id) on delete cascade
);

create table billing.payments (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null,
  invoice_id uuid not null,
  amount numeric(14,2) not null check (amount > 0),
  paid_on date not null,
  method text not null check (method in ('transfer', 'card', 'check', 'cash', 'direct_debit', 'other')),
  reference text not null default '',
  voided_at timestamptz,
  created_by uuid not null,
  created_at timestamptz not null default now(),
  foreign key (tenant_id, invoice_id) references billing.documents (tenant_id, id)
);
create index on billing.payments (invoice_id);
create index on billing.payments (tenant_id, paid_on);

-- Issued documents are frozen, whoever writes. Only a quote can still be accepted or refused.
create function billing.protect_document() returns trigger language plpgsql set search_path = '' as $$
begin
  if old.status <> 'draft' then
    if tg_op = 'DELETE' then
      raise exception 'Un document émis ne peut pas être supprimé.';
    end if;
    if old.kind <> 'quote' or new.status = 'draft'
      or (to_jsonb(new) - 'status' - 'updated_at') <> (to_jsonb(old) - 'status' - 'updated_at') then
      raise exception 'Un document émis ne peut pas être modifié. Créez un avoir pour corriger une facture.';
    end if;
  end if;
  if tg_op = 'DELETE' then return old; end if;
  new.updated_at := now();
  return new;
end $$;
create trigger protect_document before update or delete on billing.documents
  for each row execute function billing.protect_document();

create function billing.protect_line() returns trigger language plpgsql set search_path = '' as $$
begin
  if (tg_op <> 'INSERT' and exists (select 1 from billing.documents where id = old.document_id and status <> 'draft'))
    or (tg_op <> 'DELETE' and exists (select 1 from billing.documents where id = new.document_id and status <> 'draft')) then
    raise exception 'Les lignes d''un document émis ne peuvent pas être modifiées.';
  end if;
  return case when tg_op = 'DELETE' then old else new end;
end $$;
create trigger protect_line before insert or update or delete on billing.document_lines
  for each row execute function billing.protect_line();

create function billing.protect_payment() returns trigger language plpgsql set search_path = '' as $$
begin
  if tg_op = 'DELETE' or old.voided_at is not null
    or (to_jsonb(new) - 'voided_at') <> (to_jsonb(old) - 'voided_at') then
    raise exception 'Un paiement enregistré ne peut être qu''annulé.';
  end if;
  return new;
end $$;
create trigger protect_payment before update or delete on billing.payments
  for each row execute function billing.protect_payment();

create function billing.today() returns date language sql stable set search_path = '' as
  $$ select (now() at time zone 'Europe/Paris')::date $$;

-- Read model with the payment situation of each invoice.
create view billing.document_overview with (security_invoker = true) as
select d.*, coalesce(d.customer ->> 'name', c.name) as customer_name, s.number as source_number,
  p.paid, cr.credited,
  case when d.kind = 'invoice' and d.status = 'issued' then d.total_ttc - p.paid - cr.credited else 0 end as balance,
  case when d.kind <> 'invoice' or d.status <> 'issued' then null
    when d.total_ttc - p.paid - cr.credited < 0 then 'to_refund'
    when d.total_ttc - p.paid - cr.credited = 0 then 'settled'
    when d.due_date < billing.today() then 'overdue'
    when p.paid + cr.credited > 0 then 'partial'
    else 'unpaid' end as payment_status
from billing.documents d
join billing.customers c on c.id = d.customer_id
left join billing.documents s on s.id = d.source_id
cross join lateral (select coalesce(sum(amount), 0) as paid from billing.payments
  where invoice_id = d.id and voided_at is null) p
cross join lateral (select coalesce(sum(total_ttc), 0) as credited from billing.documents
  where source_id = d.id and kind = 'credit_note' and status = 'issued') cr;

-- For one entity, or for all those the caller can read.
create function billing.dashboard(p_tenant uuid, p_year integer, p_entity uuid default null) returns jsonb
language sql stable set search_path = '' as $$
  with docs as (
    select *, case kind when 'credit_note' then -1 else 1 end as sign from billing.document_overview
    where tenant_id = p_tenant and (p_entity is null or entity_id = p_entity) and status = 'issued' and kind in ('invoice', 'credit_note')
  ), pay as (
    select p.* from billing.payments p join billing.documents d on d.id = p.invoice_id
    where p.tenant_id = p_tenant and (p_entity is null or d.entity_id = p_entity) and p.voided_at is null and extract(year from p.paid_on) = p_year
  )
  select jsonb_build_object(
    'year', p_year,
    'invoiced_ht', (select coalesce(sum(sign * total_ht), 0) from docs where extract(year from issue_date) = p_year),
    'invoiced_ttc', (select coalesce(sum(sign * total_ttc), 0) from docs where extract(year from issue_date) = p_year),
    'collected', (select coalesce(sum(amount), 0) from pay),
    'outstanding', (select coalesce(sum(balance), 0) from docs where balance > 0),
    'overdue', (select coalesce(sum(balance), 0) from docs where payment_status = 'overdue'),
    'overdue_count', (select count(*) from docs where payment_status = 'overdue'),
    'months', (select jsonb_agg(jsonb_build_object('month', m,
        'invoiced', (select coalesce(sum(sign * total_ttc), 0) from docs
                     where extract(year from issue_date) = p_year and extract(month from issue_date) = m),
        'collected', (select coalesce(sum(amount), 0) from pay where extract(month from paid_on) = m)) order by m)
      from generate_series(1, 12) m)
  )
$$;

-- Internal helpers -----------------------------------------------------------------------------

-- Billing is part of the finance feature. Reading stays possible without it: invoices must remain available.
create function billing.check_writer(p_tenant uuid, p_actor uuid, p_entity uuid) returns void
language plpgsql stable set search_path = '' as $$
begin
  if not private.has_permission(p_tenant, p_actor, 'finance.manage', p_entity)
    or not private.tenant_has_feature(p_tenant, 'finance') then
    raise exception 'not_authorized' using errcode = '42501';
  end if;
end $$;

-- Checks the caller's rights and locks the document for the rest of the transaction.
create function billing.lock_document(p_tenant uuid, p_actor uuid, p_id uuid) returns billing.documents
language plpgsql set search_path = '' as $$
declare d billing.documents;
begin
  select * into d from billing.documents where tenant_id = p_tenant and id = p_id for update;
  if d.id is null then raise exception 'Document introuvable.' using errcode = 'P0002'; end if;
  perform billing.check_writer(p_tenant, p_actor, d.entity_id);
  return d;
end $$;

create function billing.recompute(p_id uuid) returns void language sql set search_path = '' as $$
  with rates as (
    select vat_rate, sum(total_ht) as base, round(sum(total_ht) * vat_rate / 100, 2) as vat
    from billing.document_lines where document_id = p_id group by vat_rate
  ), totals as (
    select coalesce(sum(base), 0) as ht, coalesce(sum(vat), 0) as vat,
      coalesce(jsonb_agg(jsonb_build_object('rate', vat_rate, 'base', base, 'vat', vat) order by vat_rate desc), '[]') as detail
    from rates
  )
  update billing.documents set total_ht = t.ht, total_vat = t.vat, total_ttc = t.ht + t.vat, vat_breakdown = t.detail
  from totals t where id = p_id
$$;

create function billing.copy_lines(p_from uuid, p_to uuid) returns void language sql set search_path = '' as $$
  insert into billing.document_lines (tenant_id, document_id, position, description, item_kind, quantity, unit, unit_price, discount_percent, vat_rate)
  select tenant_id, p_to, position, description, item_kind, quantity, unit, unit_price, discount_percent, vat_rate
  from billing.document_lines where document_id = p_from
$$;

-- Operations called by the backend -------------------------------------------------------------

create function billing.save_document(p_tenant uuid, p_actor uuid, p_id uuid, p_data jsonb) returns uuid
language plpgsql security definer set search_path = '' as $$
declare d billing.documents; v_id uuid := p_id; v_exempt boolean; v_entity uuid := (p_data ->> 'entity_id')::uuid;
begin
  if p_id is null then perform billing.check_writer(p_tenant, p_actor, v_entity);
  else d := billing.lock_document(p_tenant, p_actor, p_id); end if;
  if not exists (select 1 from billing.customers where tenant_id = p_tenant and id = (p_data ->> 'customer_id')::uuid) then
    raise exception 'Client introuvable.' using errcode = 'P0002';
  end if;
  if v_id is null then
    if p_data ->> 'kind' not in ('quote', 'invoice') then
      raise exception 'Un avoir se crée à partir d''une facture.';
    end if;
    if not exists (select 1 from core.entities where tenant_id = p_tenant and id = v_entity and is_active) then
      raise exception 'Société introuvable ou inactive.' using errcode = 'P0002';
    end if;
    if not exists (select 1 from core.entities where id = v_entity and currency_code = 'EUR') then
      raise exception 'La facturation n''est disponible qu''en euros pour le moment.';
    end if;
    insert into billing.documents (tenant_id, entity_id, kind, customer_id, created_by)
    values (p_tenant, v_entity, p_data ->> 'kind', (p_data ->> 'customer_id')::uuid, p_actor) returning * into d;
    v_id := d.id;
  else
    if d.status <> 'draft' then raise exception 'Seul un brouillon peut être modifié.'; end if;
    if d.kind = 'credit_note' and d.customer_id <> (p_data ->> 'customer_id')::uuid then
      raise exception 'Le client d''un avoir est celui de la facture.';
    end if;
  end if;
  update billing.documents set customer_id = (p_data ->> 'customer_id')::uuid,
    service_date = (p_data ->> 'service_date')::date,
    purchase_order = coalesce(p_data ->> 'purchase_order', ''),
    vat_note = coalesce(p_data ->> 'vat_note', ''), notes = coalesce(p_data ->> 'notes', '')
  where id = v_id;
  select vat_exempt into v_exempt from billing.company_profiles where entity_id = d.entity_id;
  delete from billing.document_lines where document_id = v_id;
  insert into billing.document_lines (tenant_id, document_id, position, description, item_kind, quantity, unit, unit_price, discount_percent, vat_rate)
  select p_tenant, v_id, n, l ->> 'description', l ->> 'item_kind', (l ->> 'quantity')::numeric, l ->> 'unit',
    (l ->> 'unit_price')::numeric, coalesce((l ->> 'discount_percent')::numeric, 0),
    case when v_exempt and d.kind <> 'credit_note' then 0 else (l ->> 'vat_rate')::numeric end
  from jsonb_array_elements(p_data -> 'lines') with ordinality as x(l, n);
  perform billing.recompute(v_id);
  return v_id;
end $$;

create function billing.delete_draft(p_tenant uuid, p_actor uuid, p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare d billing.documents;
begin
  d := billing.lock_document(p_tenant, p_actor, p_id);
  if d.status <> 'draft' then raise exception 'Un document émis ne peut pas être supprimé.'; end if;
  delete from billing.documents where id = p_id;
end $$;

create function billing.issue_document(p_tenant uuid, p_actor uuid, p_id uuid) returns text
language plpgsql security definer set search_path = '' as $$
declare
  d billing.documents; inv billing.documents; profile billing.company_profiles; c billing.customers;
  v_seller jsonb; v_customer jsonb; v_date date := billing.today(); v_next integer; v_number text;
begin
  d := billing.lock_document(p_tenant, p_actor, p_id);
  if d.status <> 'draft' then raise exception 'Ce document est déjà émis.'; end if;
  if not exists (select 1 from billing.document_lines where document_id = p_id) then
    raise exception 'Ajoutez au moins une ligne.';
  end if;
  select * into profile from billing.company_profiles where entity_id = d.entity_id;
  if profile.entity_id is null then
    raise exception 'Renseignez d''abord les informations de votre société dans les paramètres.';
  end if;
  v_seller := to_jsonb(profile);

  if d.kind = 'credit_note' then
    inv := billing.lock_document(p_tenant, p_actor, d.source_id);
    -- The invoice's customer and VAT regime apply, even if they have changed since.
    v_customer := inv.customer;
    v_seller := v_seller || jsonb_build_object('vat_exempt', inv.seller -> 'vat_exempt',
      'vat_exempt_note', inv.seller -> 'vat_exempt_note', 'vat_number', inv.seller -> 'vat_number');
    if exists (
      select 1 from (select vat_rate, sum(total_ht) as ht from billing.document_lines
        where document_id = p_id or document_id in (select id from billing.documents
          where source_id = inv.id and kind = 'credit_note' and status = 'issued') group by vat_rate) credit
      left join (select vat_rate, sum(total_ht) as ht from billing.document_lines
        where document_id = inv.id group by vat_rate) invoiced using (vat_rate)
      where credit.ht > coalesce(invoiced.ht, 0)
    ) or d.total_ttc + (select coalesce(sum(total_ttc), 0) from billing.documents
        where source_id = inv.id and kind = 'credit_note' and status = 'issued') > inv.total_ttc then
      raise exception 'Le total des avoirs dépasse le montant de la facture.';
    end if;
  else
    select * into c from billing.customers where id = d.customer_id;
    if trim(c.address) = '' or trim(c.city) = '' or trim(c.postal_code) = '' then
      raise exception 'L''adresse du client est incomplète.';
    end if;
    if d.kind = 'invoice' and c.kind = 'company' and c.country_code = 'FR' and c.siren = '' then
      raise exception 'Le SIREN du client est obligatoire pour une entreprise française.';
    end if;
    v_customer := to_jsonb(c);
    if profile.vat_exempt and d.total_vat <> 0 then
      raise exception 'Votre entreprise est en franchise de TVA : enregistrez à nouveau le brouillon pour retirer la TVA.';
    end if;
  end if;
  if d.vat_note = '' and not (v_seller ->> 'vat_exempt')::boolean
    and exists (select 1 from billing.document_lines where document_id = p_id and vat_rate = 0) then
    raise exception 'Indiquez le motif d''exonération pour les lignes sans TVA.';
  end if;

  insert into billing.counters as k (entity_id, kind, year, last_number)
  values (d.entity_id, d.kind, extract(year from v_date), 1)
  on conflict (entity_id, kind, year) do update set last_number = k.last_number + 1
  returning last_number into v_next;
  v_number := case d.kind when 'quote' then 'DE' when 'invoice' then 'FA' else 'AV' end
    || '-' || extract(year from v_date) || '-' || lpad(v_next::text, greatest(4, length(v_next::text)), '0');

  update billing.documents set status = 'issued', number = v_number, issue_date = v_date,
    due_date = case d.kind when 'quote' then v_date + 30
      when 'invoice' then v_date + coalesce(c.payment_terms_days, profile.payment_terms_days) end,
    service_date = case when d.kind = 'invoice' then coalesce(d.service_date, v_date) else d.service_date end,
    seller = v_seller, customer = v_customer
  where id = p_id;
  perform private.log(p_tenant, p_actor, d.kind || '.issued', 'billing', p_id, jsonb_build_object('number', v_number, 'total_ttc', d.total_ttc));
  return v_number;
end $$;

create function billing.answer_quote(p_tenant uuid, p_actor uuid, p_id uuid, p_accepted boolean) returns void
language plpgsql security definer set search_path = '' as $$
declare d billing.documents;
begin
  d := billing.lock_document(p_tenant, p_actor, p_id);
  if d.kind <> 'quote' or d.status = 'draft' then raise exception 'Seul un devis émis peut être accepté ou refusé.'; end if;
  if exists (select 1 from billing.documents where source_id = p_id) then raise exception 'Ce devis est déjà facturé.'; end if;
  update billing.documents set status = case when p_accepted then 'accepted' else 'refused' end where id = p_id;
  perform private.log(p_tenant, p_actor, case when p_accepted then 'quote.accepted' else 'quote.refused' end, 'billing', p_id);
end $$;

create function billing.invoice_quote(p_tenant uuid, p_actor uuid, p_id uuid) returns uuid
language plpgsql security definer set search_path = '' as $$
declare d billing.documents; v_id uuid;
begin
  d := billing.lock_document(p_tenant, p_actor, p_id);
  if d.kind <> 'quote' or d.status not in ('issued', 'accepted') then
    raise exception 'Seul un devis émis ou accepté peut être facturé.';
  end if;
  if exists (select 1 from billing.documents where source_id = p_id) then raise exception 'Ce devis est déjà facturé.'; end if;
  insert into billing.documents (tenant_id, entity_id, kind, customer_id, source_id, service_date, purchase_order, vat_note, notes, created_by)
  values (p_tenant, d.entity_id, 'invoice', d.customer_id, p_id, d.service_date, d.purchase_order, d.vat_note, d.notes, p_actor) returning id into v_id;
  perform billing.copy_lines(p_id, v_id);
  perform billing.recompute(v_id);
  if d.status = 'issued' then
    update billing.documents set status = 'accepted' where id = p_id;
    perform private.log(p_tenant, p_actor, 'quote.accepted', 'billing', p_id);
  end if;
  return v_id;
end $$;

create function billing.credit_invoice(p_tenant uuid, p_actor uuid, p_id uuid) returns uuid
language plpgsql security definer set search_path = '' as $$
declare d billing.documents; v_id uuid;
begin
  d := billing.lock_document(p_tenant, p_actor, p_id);
  if d.kind <> 'invoice' or d.status <> 'issued' then raise exception 'Seule une facture émise peut donner lieu à un avoir.'; end if;
  if exists (select 1 from billing.documents where source_id = p_id and kind = 'credit_note' and status = 'draft') then
    raise exception 'Un avoir en brouillon existe déjà pour cette facture.';
  end if;
  insert into billing.documents (tenant_id, entity_id, kind, customer_id, source_id, purchase_order, vat_note, created_by)
  values (p_tenant, d.entity_id, 'credit_note', d.customer_id, p_id, d.purchase_order, d.vat_note, p_actor) returning id into v_id;
  perform billing.copy_lines(p_id, v_id);
  perform billing.recompute(v_id);
  return v_id;
end $$;

create function billing.add_payment(p_tenant uuid, p_actor uuid, p_id uuid, p_amount numeric, p_paid_on date, p_method text, p_reference text)
returns uuid language plpgsql security definer set search_path = '' as $$
declare d billing.documents; v_id uuid; v_balance numeric;
begin
  d := billing.lock_document(p_tenant, p_actor, p_id);
  if d.kind <> 'invoice' or d.status <> 'issued' then raise exception 'Seule une facture émise peut être payée.'; end if;
  if p_paid_on > billing.today() then raise exception 'La date de paiement est dans le futur.'; end if;
  select balance into v_balance from billing.document_overview where id = p_id;
  if p_amount > v_balance then raise exception 'Le paiement dépasse le reste à payer (% €).', v_balance; end if;
  insert into billing.payments (tenant_id, invoice_id, amount, paid_on, method, reference, created_by)
  values (p_tenant, p_id, p_amount, p_paid_on, p_method, p_reference, p_actor) returning id into v_id;
  perform private.log(p_tenant, p_actor, 'payment.added', 'billing', v_id, jsonb_build_object('invoice', d.number, 'amount', p_amount));
  return v_id;
end $$;

create function billing.void_payment(p_tenant uuid, p_actor uuid, p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare v_invoice uuid;
begin
  select invoice_id into v_invoice from billing.payments where tenant_id = p_tenant and id = p_id;
  if v_invoice is null then raise exception 'Paiement introuvable.' using errcode = 'P0002'; end if;
  perform billing.lock_document(p_tenant, p_actor, v_invoice);
  update billing.payments set voided_at = now() where tenant_id = p_tenant and id = p_id and voided_at is null;
  if not found then raise exception 'Ce paiement est déjà annulé.' using errcode = 'P0002'; end if;
  perform private.log(p_tenant, p_actor, 'payment.voided', 'billing', p_id);
end $$;

-- Access ---------------------------------------------------------------------------------------

do $$ declare t text; begin
  foreach t in array array['company_profiles', 'customers', 'products', 'documents', 'document_lines', 'payments'] loop
    execute format('alter table billing.%I enable row level security', t);
  end loop;
  -- Customers and products are shared by the entities of a company.
  foreach t in array array['customers', 'products'] loop
    execute format($p$create policy billing_read on billing.%I for select to authenticated
      using (private.has_permission_somewhere(tenant_id, (select auth.uid()), 'finance.read'))$p$, t);
  end loop;
  foreach t in array array['company_profiles', 'documents'] loop
    execute format($p$create policy billing_read on billing.%I for select to authenticated
      using (private.has_permission(tenant_id, (select auth.uid()), 'finance.read', entity_id))$p$, t);
  end loop;
end $$;
-- Readable when their document is.
create policy billing_read on billing.document_lines for select to authenticated
  using (exists (select 1 from billing.documents d where d.id = document_id));
create policy billing_read on billing.payments for select to authenticated
  using (exists (select 1 from billing.documents d where d.id = invoice_id));
alter table billing.counters enable row level security;

grant usage on schema billing to authenticated, service_role;
grant select on billing.company_profiles, billing.customers, billing.products, billing.documents,
  billing.document_lines, billing.payments, billing.document_overview to authenticated, service_role;
grant insert, update on billing.company_profiles, billing.customers, billing.products to service_role;

revoke all on all functions in schema billing from public, anon, authenticated;
grant execute on function billing.today(), billing.dashboard(uuid, integer, uuid) to authenticated, service_role;
grant execute on function billing.save_document(uuid, uuid, uuid, jsonb), billing.delete_draft(uuid, uuid, uuid),
  billing.issue_document(uuid, uuid, uuid), billing.answer_quote(uuid, uuid, uuid, boolean),
  billing.invoice_quote(uuid, uuid, uuid), billing.credit_invoice(uuid, uuid, uuid),
  billing.add_payment(uuid, uuid, uuid, numeric, date, text, text), billing.void_payment(uuid, uuid, uuid) to service_role;
