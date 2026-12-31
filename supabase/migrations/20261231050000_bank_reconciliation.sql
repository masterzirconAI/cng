-- Bank statements read from a file, and their reconciliation with the ledger.

insert into core.setting_definitions (key, scope, section, position, label, help, kind, default_value, minimum, maximum) values
  ('accounting.bank_match_days', 'tenant', 'Comptabilité', 1, 'Écart de dates accepté pour un rapprochement automatique (jours)', 'Entre la date de l''écriture et celle de la banque. Le montant doit toujours être identique.', 'integer', '5', 0, 30);

create table finance.bank_accounts (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null,
  entity_id uuid not null,
  account_id uuid not null references finance.accounts(id),
  name text not null check (length(trim(name)) between 1 and 100),
  iban text not null default '',
  starts_on date not null,  -- what is older was already reconciled elsewhere
  is_active boolean not null default true,
  unique (tenant_id, id), unique (entity_id, account_id),
  foreign key (tenant_id, entity_id) references core.entities (tenant_id, id)
);
create table finance.bank_imports (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null,
  bank_account_id uuid not null,
  file_name text not null,
  line_count integer not null,
  balance numeric(16,2), balance_on date, check ((balance is null) = (balance_on is null)),
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  foreign key (tenant_id, bank_account_id) references finance.bank_accounts (tenant_id, id)
);
create index on finance.bank_imports (bank_account_id, balance_on);
create table finance.bank_lines (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null,
  bank_account_id uuid not null,
  import_id uuid not null references finance.bank_imports(id) on delete cascade,
  operation_date date not null,
  label text not null,
  amount numeric(16,2) not null check (amount <> 0),  -- positive: money received
  fingerprint text not null,  -- the same line read again from another file is ignored
  unique (bank_account_id, fingerprint),
  foreign key (tenant_id, bank_account_id) references finance.bank_accounts (tenant_id, id)
);
create index on finance.bank_lines (bank_account_id, operation_date);
create table finance.bank_matches (
  journal_line_id uuid primary key references finance.journal_lines(id),
  bank_line_id uuid not null references finance.bank_lines(id),
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now()
);
create index on finance.bank_matches (bank_line_id);
-- « PRLV EDF » always goes to the same account.
create table finance.bank_rules (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references platform.tenants(id) on delete cascade,
  contains text not null check (length(trim(contains)) between 3 and 100),
  account_id uuid not null references finance.accounts(id)
);
create unique index on finance.bank_rules (tenant_id, lower(contains));
do $$ declare t text; begin
  foreach t in array array['bank_accounts', 'bank_imports', 'bank_lines', 'bank_matches', 'bank_rules'] loop
    execute format('alter table finance.%I enable row level security', t);
    execute format('revoke all on finance.%I from public, anon, authenticated', t);
  end loop;
end $$;

create function private.keep_matched_line() returns trigger language plpgsql set search_path = '' as $$
begin
  if exists (select 1 from finance.bank_matches where journal_line_id = old.id) then raise exception 'Cette écriture est rapprochée avec la banque. Défaites d''abord ce rapprochement.'; end if;
  return old;
end $$;
create trigger keep_matched before delete on finance.journal_lines for each row execute function private.keep_matched_line();

create function private.bank_account(p_tenant uuid, p_actor uuid, p_id uuid, p_write boolean) returns finance.bank_accounts language plpgsql set search_path = '' as $$
declare b finance.bank_accounts;
begin
  select * into b from finance.bank_accounts where tenant_id = p_tenant and id = p_id;
  if b.id is null or not private.has_permission(p_tenant, p_actor, 'finance.read', b.entity_id) then raise exception 'Compte bancaire introuvable.' using errcode = 'P0002'; end if;
  if p_write then perform private.lock_ledger(p_tenant, p_actor, b.entity_id, 'finance.manage'); end if;
  return b;
end $$;

-- Lines of the ledger for this bank account that no bank line explains yet.
create function private.unmatched_ledger(b finance.bank_accounts) returns table (id uuid, entry_id uuid, entry_date date, label text, piece_ref text, amount numeric, posted boolean)
language sql stable set search_path = '' as $$
  select l.id, e.id, e.entry_date, coalesce(nullif(l.label, ''), e.description), e.piece_ref, l.debit - l.credit, e.status = 'posted'
  from finance.journal_lines l join finance.journal_entries e on e.id = l.journal_entry_id join finance.journals j on j.id = e.journal_id
  where l.account_id = b.account_id and e.entity_id = b.entity_id and e.entry_date >= b.starts_on and j.journal_type <> 'opening'
    and not exists (select 1 from finance.bank_matches m where m.journal_line_id = l.id)
$$;

create function finance.list_bank_accounts(p_tenant uuid, p_actor uuid, p_entity uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  if not private.has_permission(p_tenant, p_actor, 'finance.read', p_entity) then raise exception 'Société introuvable.' using errcode = 'P0002'; end if;
  return (select coalesce(jsonb_agg(jsonb_build_object('id', b.id, 'name', b.name, 'iban', b.iban, 'starts_on', b.starts_on, 'is_active', b.is_active, 'account', a.code,
      'last_line', (select max(operation_date) from finance.bank_lines where bank_account_id = b.id),
      'to_match', (select count(*) from finance.bank_lines l where l.bank_account_id = b.id and not exists (select 1 from finance.bank_matches m where m.bank_line_id = l.id))) order by a.code), '[]')
    from finance.bank_accounts b join finance.accounts a on a.id = b.account_id where b.tenant_id = p_tenant and b.entity_id = p_entity);
end $$;

create function finance.save_bank_account(p_tenant uuid, p_actor uuid, p_id uuid, p_entity uuid, p_account text, p_name text, p_iban text, p_starts_on date, p_is_active boolean) returns uuid
language plpgsql security definer set search_path = '' as $$
declare v_account uuid; v_id uuid := p_id; b finance.bank_accounts;
begin
  if p_id is not null then b := private.bank_account(p_tenant, p_actor, p_id, true); end if;
  perform private.lock_ledger(p_tenant, p_actor, p_entity, 'finance.manage');
  select id into v_account from finance.accounts where tenant_id = p_tenant and code = p_account and code like '51%' and is_active;
  if v_account is null then raise exception 'Choisissez un compte actif du plan comptable qui commence par 51.'; end if;
  if exists (select 1 from finance.bank_accounts where entity_id = p_entity and account_id = v_account and id is distinct from p_id) then raise exception 'Ce compte comptable est déjà celui d''une autre banque.'; end if;
  if p_id is null then
    insert into finance.bank_accounts (tenant_id, entity_id, account_id, name, iban, starts_on, is_active) values (p_tenant, p_entity, v_account, p_name, p_iban, p_starts_on, p_is_active) returning id into v_id;
  else
    if b.entity_id <> p_entity then raise exception 'Un compte bancaire ne change pas de société.'; end if;
    if (b.account_id <> v_account or b.starts_on <> p_starts_on) and exists (select 1 from finance.bank_lines where bank_account_id = p_id) then
      raise exception 'Des relevés sont déjà chargés : le compte comptable et la date de départ ne changent plus.'; end if;
    update finance.bank_accounts set account_id = v_account, name = p_name, iban = p_iban, starts_on = p_starts_on, is_active = p_is_active where id = p_id;
  end if;
  perform private.log(p_tenant, p_actor, 'bank_account.saved', 'bank_account', v_id, jsonb_build_object('name', p_name));
  return v_id;
end $$;

create function private.match_automatically(b finance.bank_accounts, p_actor uuid) returns integer language plpgsql set search_path = '' as $$
declare v_count integer;
begin
  -- Only when neither side has another candidate.
  with pairs as (
    select l.id as bank_line, u.id as journal_line, count(*) over (partition by l.id) as a, count(*) over (partition by u.id) as z
    from finance.bank_lines l join private.unmatched_ledger(b) u on u.amount = l.amount and abs(u.entry_date - l.operation_date) <= private.setting_number(b.tenant_id, 'accounting.bank_match_days')
    where l.bank_account_id = b.id and not exists (select 1 from finance.bank_matches m where m.bank_line_id = l.id))
  insert into finance.bank_matches (journal_line_id, bank_line_id, created_by) select journal_line, bank_line, p_actor from pairs where a = 1 and z = 1;
  get diagnostics v_count = row_count;
  return v_count;
end $$;

create function finance.import_bank_lines(p_tenant uuid, p_actor uuid, p_id uuid, p_file_name text, p_iban text, p_lines jsonb, p_balance numeric, p_balance_on date) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare b finance.bank_accounts := private.bank_account(p_tenant, p_actor, p_id, true); v_import uuid; v_created integer;
begin
  if not b.is_active then raise exception 'Ce compte bancaire est inactif.'; end if;
  -- Some banks give only the account number, which is a part of the IBAN.
  if b.iban <> '' and p_iban <> '' and strpos(b.iban, p_iban) = 0 and strpos(p_iban, b.iban) = 0 then raise exception 'Ce relevé est celui d''un autre compte (%).', p_iban; end if;
  insert into finance.bank_imports (tenant_id, bank_account_id, file_name, line_count, balance, balance_on, created_by)
  values (p_tenant, p_id, p_file_name, jsonb_array_length(p_lines), p_balance, p_balance_on, p_actor) returning id into v_import;
  insert into finance.bank_lines (tenant_id, bank_account_id, import_id, operation_date, label, amount, fingerprint)
  select p_tenant, p_id, v_import, (x ->> 'date')::date, x ->> 'label', (x ->> 'amount')::numeric, x ->> 'fingerprint' from jsonb_array_elements(p_lines) x
  where (x ->> 'date')::date >= b.starts_on on conflict (bank_account_id, fingerprint) do nothing;
  get diagnostics v_created = row_count;
  perform private.log(p_tenant, p_actor, 'bank_statement.imported', 'bank_account', p_id, jsonb_build_object('name', b.name, 'file', p_file_name, 'count', v_created));
  return jsonb_build_object('created', v_created, 'ignored', jsonb_array_length(p_lines) - v_created, 'matched', private.match_automatically(b, p_actor));
end $$;

create function finance.match_bank(p_tenant uuid, p_actor uuid, p_id uuid) returns integer
language plpgsql security definer set search_path = '' as $$
begin return private.match_automatically(private.bank_account(p_tenant, p_actor, p_id, true), p_actor); end $$;

-- Each line with what may explain it: entries of the same amount, unpaid invoices, and the account of a rule.
create function finance.list_bank_lines(p_tenant uuid, p_actor uuid, p_id uuid, p_matched boolean, p_search text, p_offset int, p_limit int) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare b finance.bank_accounts := private.bank_account(p_tenant, p_actor, p_id, false);
begin
  return (select coalesce(jsonb_agg(to_jsonb(x) order by x.operation_date desc, x.id), '[]') from (
    select l.id, l.operation_date, l.label, l.amount,
      (select jsonb_agg(jsonb_build_object('entry_id', e.id, 'number', e.entry_number, 'entry_date', e.entry_date, 'label', e.description) order by e.entry_date) from finance.bank_matches m
        join finance.journal_lines j on j.id = m.journal_line_id join finance.journal_entries e on e.id = j.journal_entry_id where m.bank_line_id = l.id) as matches,
      case when not p_matched then (select coalesce(jsonb_agg(to_jsonb(c)), '[]') from (select u.id, u.entry_date, u.label, u.piece_ref, u.amount from private.unmatched_ledger(b) u
        where u.amount = l.amount and abs(u.entry_date - l.operation_date) <= 60 order by abs(u.entry_date - l.operation_date) limit 3) c) end as candidates,
      case when not p_matched and l.amount > 0 then (select coalesce(jsonb_agg(to_jsonb(c)), '[]') from (select d.id, d.number, d.customer ->> 'name' as name, d.balance from billing.document_overview d
          where d.entity_id = b.entity_id and d.kind = 'invoice' and d.status = 'issued' and d.balance > 0 and d.issue_date <= l.operation_date
            and (d.balance = l.amount or (d.balance > l.amount and strpos(lower(l.label), lower(d.number)) > 0))
          order by strpos(lower(l.label), lower(d.number)) > 0 desc, strpos(lower(l.label), lower(d.customer ->> 'name')) > 0 desc, d.issue_date limit 3) c)
        when not p_matched then (select coalesce(jsonb_agg(to_jsonb(c)), '[]') from (select i.id, i.supplier_invoice_number as number, s.legal_name as name, i.total as balance
          from procurement.supplier_invoices i join procurement.suppliers s on s.id = i.supplier_id
          where i.entity_id = b.entity_id and i.status = 'approved' and i.total = -l.amount and i.invoice_date <= l.operation_date
          order by strpos(lower(l.label), lower(i.supplier_invoice_number)) > 0 desc, strpos(lower(l.label), lower(s.legal_name)) > 0 desc, i.invoice_date limit 3) c) end as invoices,
      case when not p_matched then (select a.code from finance.bank_rules r join finance.accounts a on a.id = r.account_id and a.is_active
        where r.tenant_id = p_tenant and strpos(lower(l.label), lower(r.contains)) > 0 order by length(r.contains) desc limit 1) end as suggested_account
    from finance.bank_lines l where l.bank_account_id = p_id and (p_search = '' or strpos(lower(l.label), lower(p_search)) > 0)
      and exists (select 1 from finance.bank_matches m where m.bank_line_id = l.id) = p_matched
    order by l.operation_date desc, l.id offset p_offset limit p_limit) x);
end $$;

create function private.lock_bank_line(p_tenant uuid, p_actor uuid, p_id uuid, p_free boolean) returns finance.bank_lines language plpgsql set search_path = '' as $$
declare l finance.bank_lines;
begin
  select * into l from finance.bank_lines where tenant_id = p_tenant and id = p_id;
  if l.id is null then raise exception 'Opération introuvable.' using errcode = 'P0002'; end if;
  perform private.bank_account(p_tenant, p_actor, l.bank_account_id, true);
  if p_free and exists (select 1 from finance.bank_matches where bank_line_id = p_id) then raise exception 'Cette opération est déjà rapprochée.'; end if;
  return l;
end $$;

-- One bank line explains one entry or several, for the same total.
create function finance.match_bank_line(p_tenant uuid, p_actor uuid, p_id uuid, p_lines uuid[]) returns void
language plpgsql security definer set search_path = '' as $$
declare l finance.bank_lines := private.lock_bank_line(p_tenant, p_actor, p_id, true); b finance.bank_accounts; v_count integer; v_sum numeric;
begin
  select * into b from finance.bank_accounts where id = l.bank_account_id;
  select count(*), sum(amount) into v_count, v_sum from private.unmatched_ledger(b) where id = any (p_lines);
  if v_count <> cardinality(p_lines) then raise exception 'Une de ces écritures n''est pas à rapprocher avec ce compte.'; end if;
  if v_sum <> l.amount then raise exception 'Les écritures choisies font %, la banque indique %.', private.euros(v_sum), private.euros(l.amount); end if;
  insert into finance.bank_matches (journal_line_id, bank_line_id, created_by) select unnest(p_lines), p_id, p_actor;
end $$;

create function finance.unmatch_bank_line(p_tenant uuid, p_actor uuid, p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform private.lock_bank_line(p_tenant, p_actor, p_id, false);
  delete from finance.bank_matches where bank_line_id = p_id;
  if not found then raise exception 'Cette opération n''est pas rapprochée.'; end if;
end $$;

-- A draft for a bank line that nothing explains: fees, a direct debit, a loan…
create function finance.book_bank_line(p_tenant uuid, p_actor uuid, p_id uuid, p_account text, p_description text, p_remember text) returns uuid
language plpgsql security definer set search_path = '' as $$
declare l finance.bank_lines := private.lock_bank_line(p_tenant, p_actor, p_id, true); b finance.bank_accounts; v_bank text; v_journal uuid; v_entry uuid;
begin
  select * into b from finance.bank_accounts where id = l.bank_account_id;
  select code into v_bank from finance.accounts where id = b.account_id;
  if p_account = v_bank then raise exception 'Choisissez un autre compte que celui de la banque.'; end if;
  select id into v_journal from finance.journals where tenant_id = p_tenant and code = 'BQ';
  v_entry := finance.save_entry(p_tenant, p_actor, null, b.entity_id, v_journal, l.operation_date, '', p_description, jsonb_build_array(
    private.line(v_bank, greatest(l.amount, 0), greatest(-l.amount, 0)), private.line(p_account, greatest(-l.amount, 0), greatest(l.amount, 0))));
  insert into finance.bank_matches (journal_line_id, bank_line_id, created_by) select id, p_id, p_actor from finance.journal_lines where journal_entry_id = v_entry and account_id = b.account_id;
  if p_remember <> '' then
    if strpos(lower(l.label), lower(p_remember)) = 0 then raise exception 'Ce texte n''est pas dans le libellé de la banque.'; end if;
    insert into finance.bank_rules (tenant_id, contains, account_id) select p_tenant, p_remember, id from finance.accounts where tenant_id = p_tenant and code = p_account
    on conflict (tenant_id, lower(contains)) do update set account_id = excluded.account_id;
  end if;
  return v_entry;
end $$;

-- Records the payment of an invoice from its bank line, with its draft entry on the account of this bank.
create function finance.pay_from_bank_line(p_tenant uuid, p_actor uuid, p_id uuid, p_invoice uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare l finance.bank_lines := private.lock_bank_line(p_tenant, p_actor, p_id, true); b finance.bank_accounts; y finance.fiscal_years; v_event record; v_source uuid; v_type text; v_entry uuid;
begin
  select * into b from finance.bank_accounts where id = l.bank_account_id;
  if l.amount > 0 then
    if not exists (select 1 from billing.documents where tenant_id = p_tenant and entity_id = b.entity_id and id = p_invoice) then raise exception 'Facture introuvable.' using errcode = 'P0002'; end if;
    v_type := 'payment';
    v_source := billing.add_payment(p_tenant, p_actor, p_invoice, l.amount, l.operation_date, 'transfer', left(l.label, 100));
  else
    if not exists (select 1 from procurement.supplier_invoices where tenant_id = p_tenant and entity_id = b.entity_id and id = p_invoice and total = -l.amount) then
      raise exception 'Le montant n''est pas celui de la facture.'; end if;
    v_type := 'supplier_payment'; v_source := p_invoice;
    perform procurement.pay_invoice(p_tenant, p_actor, p_invoice, l.operation_date);
  end if;
  y := private.open_year(b.entity_id, l.operation_date);
  if y.id is null then raise exception 'Cette date n''est pas dans une période ouverte.'; end if;
  select v.*, j.id as journal_id into v_event from private.accounting_events(b.entity_id) v join finance.journals j on j.tenant_id = p_tenant and j.code = v.journal where v.source_type = v_type and v.source_id = v_source;
  insert into finance.journal_entries (tenant_id, entity_id, journal_id, fiscal_year_id, entry_date, piece_ref, piece_date, description, source_type, source_id, created_by)
  values (p_tenant, b.entity_id, v_event.journal_id, y.id, l.operation_date, v_event.piece_ref, l.operation_date, v_event.description, v_type, v_source, p_actor) returning id into v_entry;
  perform private.write_lines(p_tenant, v_entry, v_event.lines);
  update finance.journal_lines set account_id = b.account_id where journal_entry_id = v_entry and account_id = (select id from finance.accounts where tenant_id = p_tenant and code = '512000');
  insert into finance.bank_matches (journal_line_id, bank_line_id, created_by) select id, p_id, p_actor from finance.journal_lines where journal_entry_id = v_entry and account_id = b.account_id;
end $$;

create function finance.list_bank_rules(p_tenant uuid, p_actor uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  if not private.has_permission_somewhere(p_tenant, p_actor, 'finance.read') then raise exception 'not_authorized' using errcode = '42501'; end if;
  return (select coalesce(jsonb_agg(jsonb_build_object('id', r.id, 'contains', r.contains, 'account', a.code, 'account_name', a.name) order by lower(r.contains)), '[]')
    from finance.bank_rules r join finance.accounts a on a.id = r.account_id where r.tenant_id = p_tenant);
end $$;
create function finance.delete_bank_rule(p_tenant uuid, p_actor uuid, p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform private.require_right_somewhere(p_tenant, p_actor, 'finance.manage', 'finance');
  delete from finance.bank_rules where tenant_id = p_tenant and id = p_id;
  if not found then raise exception 'Règle introuvable.' using errcode = 'P0002'; end if;
end $$;

-- The reconciliation report: what the bank shows, what the ledger shows, and what explains the difference.
create function finance.bank_report(p_tenant uuid, p_actor uuid, p_id uuid, p_until date) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare b finance.bank_accounts := private.bank_account(p_tenant, p_actor, p_id, false); i finance.bank_imports; v_bank numeric; v_ledger numeric; v_entries jsonb; v_lines jsonb; v_expected numeric;
begin
  -- The closest balance the bank gave, moved to the date with the lines in between.
  select * into i from finance.bank_imports where bank_account_id = p_id and balance is not null order by abs(balance_on - p_until), created_at desc limit 1;
  if i.id is not null then
    v_bank := i.balance + coalesce((select sum(case when operation_date > i.balance_on then amount else -amount end) from finance.bank_lines
      where bank_account_id = p_id and operation_date > least(i.balance_on, p_until) and operation_date <= greatest(i.balance_on, p_until)), 0);
  end if;
  select coalesce(sum(l.debit - l.credit), 0) into v_ledger from finance.journal_lines l join finance.journal_entries e on e.id = l.journal_entry_id
  where e.entity_id = b.entity_id and l.account_id = b.account_id and e.entry_date <= p_until
    and e.fiscal_year_id = (select id from finance.fiscal_years where entity_id = b.entity_id and p_until between starts_on and ends_on);
  -- Matched, but on the other side of the date: still a difference on that day.
  select coalesce(jsonb_agg(to_jsonb(x) order by x.entry_date), '[]'), coalesce(sum(x.amount), 0) into v_entries, v_expected from (
    select u.id, u.entry_date, u.label, u.piece_ref, u.amount from private.unmatched_ledger(b) u where u.entry_date <= p_until
    union all select l.id, e.entry_date, e.description, e.piece_ref, l.debit - l.credit from finance.bank_matches m join finance.bank_lines k on k.id = m.bank_line_id
      join finance.journal_lines l on l.id = m.journal_line_id join finance.journal_entries e on e.id = l.journal_entry_id
      where k.bank_account_id = p_id and e.entry_date <= p_until and k.operation_date > p_until) x;
  v_expected := v_ledger - v_expected;
  select coalesce(jsonb_agg(to_jsonb(x) order by x.operation_date), '[]'), v_expected + coalesce(sum(x.amount), 0) into v_lines, v_expected from (
    select k.id, k.operation_date, k.label, k.amount from finance.bank_lines k where k.bank_account_id = p_id and k.operation_date <= p_until and not exists (
      select 1 from finance.bank_matches m join finance.journal_lines l on l.id = m.journal_line_id join finance.journal_entries e on e.id = l.journal_entry_id where m.bank_line_id = k.id and e.entry_date <= p_until)) x;
  return jsonb_build_object('until', p_until, 'bank_balance', v_bank, 'balance_from', i.balance_on, 'ledger_balance', v_ledger, 'entries', v_entries, 'lines', v_lines, 'gap', v_bank - v_expected,
    'drafts', (select count(*) from finance.journal_entries e join finance.journal_lines l on l.journal_entry_id = e.id where e.entity_id = b.entity_id and l.account_id = b.account_id and e.status = 'draft' and e.entry_date <= p_until));
end $$;

do $$ declare f regprocedure; begin
  for f in select oid::regprocedure from pg_proc where pronamespace in ('finance'::regnamespace, 'private'::regnamespace) and proname in ('keep_matched_line', 'bank_account', 'unmatched_ledger',
    'list_bank_accounts', 'save_bank_account', 'match_automatically', 'import_bank_lines', 'match_bank', 'list_bank_lines', 'lock_bank_line', 'match_bank_line', 'unmatch_bank_line', 'book_bank_line',
    'pay_from_bank_line', 'list_bank_rules', 'delete_bank_rule', 'bank_report') loop
    execute format('revoke all on function %s from public, anon, authenticated', f);
    if f::text like 'finance.%' then execute format('grant execute on function %s to service_role', f); end if;
  end loop;
end $$;
