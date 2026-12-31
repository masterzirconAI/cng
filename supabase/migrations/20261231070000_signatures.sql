-- Simple electronic signature of a PDF: a personal link, a code sent by e-mail, then an evidence page added to the document.
-- It is neither advanced nor qualified: those need an identity check by a trust service provider.

insert into core.setting_definitions (key, scope, section, position, label, help, kind, default_value, minimum, maximum) values
  ('signature.enabled', 'tenant', 'Signature électronique', 1, 'Autoriser la signature électronique', 'Signature simple : un lien personnel et un code reçu par e-mail.', 'boolean', 'true', null, null),
  ('signature.days', 'tenant', 'Signature électronique', 2, 'Délai pour signer (jours)', 'Le signataire garde aussi l''accès au document signé pendant ce délai.', 'integer', '30', 1, 365),
  ('signature.reminder_days', 'tenant', 'Signature électronique', 3, 'Relancer tous les (jours)', '0 : aucune relance.', 'integer', '7', 0, 90);

create table documents.signature_requests (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null,
  document_id uuid not null,
  version_number integer not null,
  message text not null default '',
  ordered boolean not null,
  status text not null default 'open' check (status in ('open', 'sealing', 'storing', 'completed', 'declined', 'cancelled', 'expired')),
  created_by uuid references auth.users(id) on delete set null,
  requested_by text not null,  -- kept in the evidence if the account is deleted
  created_at timestamptz not null default now(),
  expires_at timestamptz not null,
  completed_at timestamptz,
  signed_version integer,
  attempts integer not null default 0,
  next_at timestamptz not null default now(),
  foreign key (tenant_id, document_id) references documents.records (tenant_id, id) on delete cascade
);
create index idx_signature_requests_document on documents.signature_requests (tenant_id, document_id);
create index idx_signature_requests_author on documents.signature_requests (created_by);
create unique index idx_signature_requests_one on documents.signature_requests (document_id) where status in ('open', 'sealing', 'storing');

create table documents.signature_signers (
  id uuid primary key default gen_random_uuid(),
  request_id uuid not null references documents.signature_requests(id) on delete cascade,
  position smallint not null,
  name text not null check (trim(name) <> ''),
  email text not null,
  status text not null default 'pending' check (status in ('waiting', 'pending', 'signed', 'declined')),
  mail_kind text check (mail_kind in ('invite', 'reminder', 'copy')),  -- the message still to send
  mail_attempts integer not null default 0,
  mail_next_at timestamptz not null default now(),
  invited_at timestamptz,
  last_mail_at timestamptz,
  opened_at timestamptz,
  code_hash text,
  code_sent_at timestamptz,
  codes_sent integer not null default 0,
  wrong_codes integer not null default 0,
  signed_at timestamptz,
  typed_name text,
  consent text,
  ip text,
  user_agent text,
  decline_reason text,
  unique (request_id, position),
  unique (request_id, email)
);
create index idx_signature_signers_mail on documents.signature_signers (mail_next_at) where mail_kind is not null;

-- Each message carries a new link; the ones before it keep working.
create table documents.signature_links (
  token_hash text primary key check (token_hash ~ '^[0-9a-f]{64}$'),
  signer_id uuid not null references documents.signature_signers(id) on delete cascade
);
create index idx_signature_links_signer on documents.signature_links (signer_id);

-- What people are signing must not change under them.
create function documents.protect_signature() returns trigger language plpgsql set search_path = '' as $$
begin
  if exists (select 1 from documents.signature_requests where document_id = new.document_id and status in ('open', 'sealing')) then
    raise exception 'Une signature est en cours sur ce document. Annulez-la pour ajouter une version.';
  end if;
  return new;
end $$;
create trigger protect_signature before insert on documents.document_versions for each row execute function documents.protect_signature();

create function private.signature_event(r documents.signature_requests, p_action text, p_email text) returns void language sql set search_path = '' as $$
  insert into audit.events (tenant_id, action, resource_type, resource_id, metadata)
  select r.tenant_id, p_action, 'document', d.id::text, jsonb_strip_nulls(jsonb_build_object('name', d.title, 'version', r.version_number, 'email', p_email)) from documents.records d where d.id = r.document_id
$$;

create function documents.request_signature(p_tenant uuid, p_actor uuid, p_id uuid, p_signers jsonb, p_message text, p_ordered boolean, p_days int) returns uuid
language plpgsql security definer set search_path = '' as $$
declare d documents.records := private.lock_document_record(p_tenant, p_actor, p_id); r documents.signature_requests;
begin
  if not private.setting_on(p_tenant, 'signature.enabled') then raise exception 'Votre entreprise n''autorise pas la signature électronique.'; end if;
  if d.status = 'archived' or d.current_version = 0 then raise exception 'Ce document est archivé.'; end if;
  if d.mime_type <> 'application/pdf' then raise exception 'Seul un PDF peut être signé.'; end if;
  if exists (select 1 from documents.signature_requests where document_id = p_id and status in ('open', 'sealing', 'storing')) then raise exception 'Une signature est déjà en cours sur ce document.'; end if;
  if exists (select 1 from documents.signature_requests where document_id = p_id and signed_version = d.current_version) then raise exception 'Cette version est déjà signée.'; end if;
  if (select count(distinct lower(x ->> 'email')) from jsonb_array_elements(p_signers) x) <> jsonb_array_length(p_signers) then raise exception 'Chaque signataire doit avoir sa propre adresse e-mail.'; end if;
  insert into documents.signature_requests (tenant_id, document_id, version_number, message, ordered, created_by, requested_by, expires_at)
  values (p_tenant, p_id, d.current_version, p_message, p_ordered, p_actor, private.email_of(p_actor),
    now() + make_interval(days => coalesce(p_days, private.setting_number(p_tenant, 'signature.days')::int))) returning * into r;
  insert into documents.signature_signers (request_id, position, name, email, status, mail_kind)
  select r.id, n, x ->> 'name', lower(x ->> 'email'), case when p_ordered and n > 1 then 'waiting' else 'pending' end, case when p_ordered and n > 1 then null else 'invite' end
  from jsonb_array_elements(p_signers) with ordinality s(x, n);
  perform private.log(p_tenant, p_actor, 'document.signature_requested', 'document', p_id, jsonb_build_object('name', d.title, 'version', d.current_version,
    'signers', (select jsonb_agg(lower(x ->> 'email')) from jsonb_array_elements(p_signers) x)));
  return r.id;
end $$;

create function documents.list_signatures(p_tenant uuid, p_actor uuid, p_id uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare d documents.records := private.readable_document(p_tenant, p_actor, p_id); v_manage boolean;
begin
  v_manage := private.can_file(p_tenant, p_actor, d.entity_id, d.module_code, true) and private.tenant_has_feature(p_tenant, 'documents');
  return jsonb_build_object('can_manage', v_manage, 'enabled', private.setting_on(p_tenant, 'signature.enabled'), 'is_pdf', d.mime_type = 'application/pdf', 'days', private.setting_number(p_tenant, 'signature.days'),
    'people', case when v_manage then (select coalesce(jsonb_agg(private.email_of(m.user_id) order by private.email_of(m.user_id)), '[]') from iam.tenant_memberships m
      where m.tenant_id = p_tenant and m.status = 'active' and not private.is_api_key(m.user_id)) else '[]' end,
    'items', (select coalesce(jsonb_agg(jsonb_build_object('id', r.id, 'version', r.version_number, 'signed_version', r.signed_version, 'status', case r.status when 'storing' then 'sealing' else r.status end,
        'message', r.message, 'ordered', r.ordered, 'requested_by', r.requested_by, 'created_at', r.created_at, 'expires_at', r.expires_at, 'completed_at', r.completed_at,
        'signers', (select jsonb_agg(jsonb_build_object('id', s.id, 'name', s.name, 'email', s.email, 'status', s.status, 'invited_at', s.invited_at, 'opened_at', s.opened_at, 'signed_at', s.signed_at,
            'decline_reason', s.decline_reason, 'mail', case when s.mail_kind is null then 'sent' when s.mail_attempts >= 5 then 'failed' else 'waiting' end) order by s.position)
          from documents.signature_signers s where s.request_id = r.id)) order by r.created_at desc), '[]')
      from documents.signature_requests r where r.document_id = p_id));
end $$;

create function documents.cancel_signature(p_tenant uuid, p_actor uuid, p_id uuid, p_request uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare d documents.records := private.lock_document_record(p_tenant, p_actor, p_id);
begin
  update documents.signature_requests set status = 'cancelled' where id = p_request and document_id = p_id and status = 'open';
  if not found then raise exception 'Cette demande n''est plus en cours.'; end if;
  perform private.log(p_tenant, p_actor, 'document.signature_cancelled', 'document', p_id, jsonb_build_object('name', d.title));
end $$;

create function documents.remind_signer(p_tenant uuid, p_actor uuid, p_id uuid, p_request uuid, p_signer uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare s documents.signature_signers;
begin
  perform private.lock_document_record(p_tenant, p_actor, p_id);
  select x.* into s from documents.signature_signers x join documents.signature_requests r on r.id = x.request_id
    where x.id = p_signer and r.id = p_request and r.document_id = p_id and r.status = 'open' and x.status = 'pending' for update of x;
  if s.id is null then raise exception 'Cette personne n''a pas à signer pour le moment.'; end if;
  if s.mail_kind is not null and s.mail_attempts < 5 then raise exception 'Un message est déjà en attente d''envoi.'; end if;
  if s.last_mail_at > now() - interval '1 hour' then raise exception 'Un message est parti il y a moins d''une heure.'; end if;
  update documents.signature_signers set mail_kind = case when s.invited_at is null then 'invite' else 'reminder' end, mail_attempts = 0, mail_next_at = now() where id = s.id;
end $$;

-- The signer, without an account ---------------------------------------------------------------

create function private.signature_state(p_token_hash text, out r documents.signature_requests, out s documents.signature_signers, out d documents.records, out state text)
language plpgsql set search_path = '' as $$
begin
  select request_id into r.id from documents.signature_signers where id = (select signer_id from documents.signature_links where token_hash = p_token_hash);
  select * into r from documents.signature_requests where id = r.id for update;  -- the request first: two signers never wait for each other
  select * into s from documents.signature_signers where id = (select signer_id from documents.signature_links where token_hash = p_token_hash) for update;
  select * into d from documents.records where id = r.document_id;
  state := case
    when s.id is null or d.status = 'archived' or not exists (select 1 from platform.tenants where id = r.tenant_id and status in ('trial', 'active')) then 'closed'
    when r.status in ('cancelled', 'declined', 'expired') then r.status
    when r.status = 'open' and r.expires_at <= now() then 'expired'
    when r.status = 'completed' then case when r.completed_at + make_interval(days => private.setting_number(r.tenant_id, 'signature.days')::int) > now() then 'completed' else 'closed' end
    when s.status = 'signed' then 'signed'
    when s.status = 'pending' and r.status = 'open' then 'ready'
    else 'closed' end;
end $$;

-- p_purpose: open, page, download (the text to sign, then the signed document).
create function documents.open_signature(p_token_hash text, p_purpose text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare x record; v documents.document_versions;
begin
  select * into x from private.signature_state(p_token_hash);
  if x.state not in ('ready', 'signed', 'completed') then return jsonb_build_object('status', x.state); end if;
  if p_purpose = 'open' and (x.s).opened_at is null then
    update documents.signature_signers set opened_at = now() where id = (x.s).id;
    perform private.signature_event(x.r, 'document.signature_opened', (x.s).email);
  end if;
  select * into v from documents.document_versions where document_id = (x.d).id and status = 'stored'
    and version_number = case when x.state = 'completed' then (x.r).signed_version else (x.r).version_number end;
  return jsonb_build_object('status', x.state, 'signer_id', (x.s).id, 'title', (x.d).title, 'company', (select name from core.entities where id = (x.d).entity_id), 'name', (x.s).name, 'email', (x.s).email,
    'message', (x.r).message, 'requested_by', (x.r).requested_by, 'expires_at', (x.r).expires_at, 'signed_at', (x.s).signed_at,
    'storage_key', v.storage_path, 'provider', v.storage_provider, 'checksum', v.checksum_sha256, 'file_name', v.file_name, 'mime_type', v.mime_type);
end $$;

create function documents.start_signature_code(p_token_hash text, p_code_hash text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare x record;
begin
  select * into x from private.signature_state(p_token_hash);
  if x.state <> 'ready' then return jsonb_build_object('status', x.state); end if;
  if (x.s).code_sent_at > now() - interval '1 minute' then return jsonb_build_object('status', 'too_soon'); end if;
  if (x.s).codes_sent >= 10 and (x.s).code_sent_at > now() - interval '1 day' then return jsonb_build_object('status', 'too_many'); end if;
  update documents.signature_signers set code_hash = p_code_hash, code_sent_at = now(), wrong_codes = 0,
    codes_sent = case when code_sent_at > now() - interval '1 day' then codes_sent + 1 else 1 end where id = (x.s).id;
  return jsonb_build_object('status', 'ready', 'email', (x.s).email, 'title', (x.d).title);
end $$;

create function documents.sign(p_token_hash text, p_code_hash text, p_name text, p_consent text, p_ip text, p_user_agent text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare x record; v_next uuid;
begin
  select * into x from private.signature_state(p_token_hash);
  if x.state <> 'ready' then return jsonb_build_object('status', x.state); end if;
  if (x.s).code_hash is null or (x.s).code_sent_at < now() - interval '10 minutes' or (x.s).wrong_codes >= 5 then return jsonb_build_object('status', 'code_expired'); end if;
  if (x.s).code_hash <> p_code_hash then
    update documents.signature_signers set wrong_codes = wrong_codes + 1 where id = (x.s).id;
    return jsonb_build_object('status', 'code_wrong');
  end if;
  update documents.signature_signers set status = 'signed', signed_at = now(), typed_name = p_name, consent = p_consent, ip = p_ip, user_agent = p_user_agent, code_hash = null, mail_kind = null
    where id = (x.s).id;
  perform private.signature_event(x.r, 'document.signed', (x.s).email);
  select id into v_next from documents.signature_signers where request_id = (x.r).id and status = 'waiting' order by position limit 1;
  if v_next is not null then
    update documents.signature_signers set status = 'pending', mail_kind = 'invite', mail_next_at = now() where id = v_next;
  elsif not exists (select 1 from documents.signature_signers where request_id = (x.r).id and status <> 'signed') then
    update documents.signature_requests set status = 'sealing', next_at = now() where id = (x.r).id;
  end if;
  perform private.notify((x.r).tenant_id, (x.r).created_by, 'documents', (x.s).name || ' a signé : ' || (x.d).title, '', null, (x.d).id);
  return jsonb_build_object('status', 'done');
end $$;

create function documents.decline_signature(p_token_hash text, p_reason text, p_ip text, p_user_agent text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare x record;
begin
  select * into x from private.signature_state(p_token_hash);
  if x.state <> 'ready' then return jsonb_build_object('status', x.state); end if;
  update documents.signature_signers set status = 'declined', decline_reason = p_reason, ip = p_ip, user_agent = p_user_agent, mail_kind = null where id = (x.s).id;
  update documents.signature_requests set status = 'declined' where id = (x.r).id;
  perform private.signature_event(x.r, 'document.signature_declined', (x.s).email);
  perform private.notify((x.r).tenant_id, (x.r).created_by, 'documents', (x.s).name || ' refuse de signer : ' || (x.d).title, p_reason, null, (x.d).id);
  return jsonb_build_object('status', 'done');
end $$;

-- The worker -------------------------------------------------------------------------------------

create function documents.claim_signature_mail(p_token_hash text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare s documents.signature_signers; r documents.signature_requests; d documents.records;
begin
  loop
    select x.* into s from documents.signature_signers x where x.mail_kind is not null and x.mail_attempts < 5 and x.mail_next_at <= now() order by x.mail_next_at limit 1 for update skip locked;
    if s.id is null then return null; end if;
    select * into r from documents.signature_requests where id = s.request_id;
    exit when (s.mail_kind = 'copy' and r.status = 'completed') or (r.status = 'open' and r.expires_at > now() and s.status = 'pending');
    update documents.signature_signers set mail_kind = null where id = s.id;
  end loop;
  select * into d from documents.records where id = r.document_id;
  update documents.signature_signers set mail_attempts = mail_attempts + 1, mail_next_at = now() + make_interval(mins => 5 * (mail_attempts + 1)) where id = s.id returning * into s;
  insert into documents.signature_links values (p_token_hash, s.id);
  if s.mail_attempts = 5 then
    perform private.notify(r.tenant_id, r.created_by, 'documents', 'E-mail de signature non reçu ? ' || s.email, 'Plusieurs envois ont échoué pour « ' || d.title || ' ».', 'signature_mail:' || s.id, d.id);
  end if;
  return jsonb_build_object('signer_id', s.id, 'attempt', s.mail_attempts, 'kind', s.mail_kind, 'name', s.name, 'email', s.email, 'title', d.title, 'message', r.message,
    'requested_by', r.requested_by, 'expires_at', r.expires_at, 'company', (select name from core.entities where id = d.entity_id), 'days', private.setting_number(r.tenant_id, 'signature.days'));
end $$;

create function documents.finish_signature_mail(p_signer uuid, p_attempt integer) returns void language sql security definer set search_path = '' as $$
  update documents.signature_signers set mail_kind = null, mail_attempts = 0, invited_at = coalesce(invited_at, now()), last_mail_at = now() where id = p_signer and mail_attempts = p_attempt
$$;

-- Everything the evidence page says, and the file it goes with.
create function documents.claim_seal() returns jsonb
language plpgsql security definer set search_path = '' as $$
declare r documents.signature_requests; d documents.records; v documents.document_versions;
begin
  select * into r from documents.signature_requests where status in ('sealing', 'storing') and next_at <= now() order by next_at limit 1 for update skip locked;
  if r.id is null then return null; end if;
  update documents.signature_requests set attempts = attempts + 1, next_at = now() + make_interval(mins => least(60, 5 * (attempts + 1))) where id = r.id returning * into r;
  select * into d from documents.records where id = r.document_id;
  select * into v from documents.document_versions where document_id = d.id and version_number = r.version_number and status = 'stored';
  if r.attempts = 5 then
    perform private.notify(r.tenant_id, r.created_by, 'documents', 'Document signé non finalisé : ' || d.title, 'Toutes les signatures sont enregistrées, mais le fichier signé n''a pas pu être créé. CNG réessaie.', 'signature_seal:' || r.id, d.id);
  end if;
  return jsonb_build_object('request_id', r.id, 'document_id', d.id, 'version', r.version_number, 'title', d.title, 'company', (select name from core.entities where id = d.entity_id),
    'requested_by', r.requested_by, 'created_at', r.created_at, 'storage_key', v.storage_path, 'provider', v.storage_provider, 'checksum', v.checksum_sha256, 'file_name', v.file_name,
    'signers', (select jsonb_agg(jsonb_build_object('name', s.name, 'email', s.email, 'typed_name', s.typed_name, 'invited_at', s.invited_at, 'opened_at', s.opened_at, 'code_sent_at', s.code_sent_at,
      'signed_at', s.signed_at, 'ip', s.ip, 'user_agent', s.user_agent, 'consent', s.consent) order by s.position) from documents.signature_signers s where s.request_id = r.id));
end $$;

create function documents.begin_seal(p_request uuid, p_file_name text, p_file_size bigint, p_checksum text, p_provider text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare r documents.signature_requests; d documents.records;
begin
  update documents.signature_requests set status = 'storing' where id = p_request and status in ('sealing', 'storing') returning * into r;
  if r.id is null then raise exception 'Signature introuvable.' using errcode = 'P0002'; end if;
  select * into d from documents.records where id = r.document_id for update;
  return private.reserve_version(d, r.created_by, p_file_name, 'application/pdf', 'pdf', p_file_size, p_checksum, p_provider);
end $$;

create function documents.finish_seal(p_request uuid, p_version_id uuid, p_stored boolean) returns void
language plpgsql security definer set search_path = '' as $$
declare r documents.signature_requests; v documents.document_versions;
begin
  select * into r from documents.signature_requests where id = p_request and status = 'storing' for update;
  if r.id is null then raise exception 'Signature introuvable.' using errcode = 'P0002'; end if;
  update documents.document_versions set status = case when p_stored then 'stored' else 'failed' end where id = p_version_id and document_id = r.document_id and status = 'pending' returning * into v;
  if v.id is null then raise exception 'Envoi introuvable.' using errcode = 'P0002'; end if;
  if not p_stored then return; end if;
  update documents.records set current_version = v.version_number, file_name = v.file_name, mime_type = v.mime_type, file_size = v.file_size, checksum_sha256 = v.checksum_sha256, updated_at = now()
    where id = r.document_id and current_version < v.version_number;
  update documents.signature_requests set status = 'completed', completed_at = now(), signed_version = v.version_number where id = r.id returning * into r;
  update documents.signature_signers set mail_kind = 'copy', mail_attempts = 0, mail_next_at = now() where request_id = r.id;
  perform private.signature_event(r, 'document.signature_completed', null);
  perform private.notify(r.tenant_id, r.created_by, 'documents', 'Document signé par tous : ' || (select title from documents.records where id = r.document_id), 'Le fichier signé est la version ' || v.version_number || '.', null, r.document_id);
end $$;

-- Once an hour: what is too late, and who must be reminded.
create function documents.run_signatures() returns void language plpgsql security definer set search_path = '' as $$
declare r documents.signature_requests;
begin
  for r in update documents.signature_requests set status = 'expired' where status = 'open' and expires_at <= now() returning * loop
    perform private.signature_event(r, 'document.signature_expired', null);
    perform private.notify(r.tenant_id, r.created_by, 'documents', 'Signature expirée : ' || (select title from documents.records where id = r.document_id),
      'N''ont pas signé : ' || (select string_agg(name, ', ' order by position) from documents.signature_signers where request_id = r.id and status <> 'signed'), null, r.document_id);
  end loop;
  update documents.signature_signers s set mail_kind = 'reminder', mail_attempts = 0, mail_next_at = now() from documents.signature_requests q
    where q.id = s.request_id and q.status = 'open' and s.status = 'pending' and s.mail_kind is null and private.setting_number(q.tenant_id, 'signature.reminder_days') > 0
      and s.last_mail_at < now() - make_interval(days => private.setting_number(q.tenant_id, 'signature.reminder_days')::int);
end $$;

do $$ declare t text; f regprocedure; begin
  foreach t in array array['signature_requests', 'signature_signers', 'signature_links'] loop
    execute format('alter table documents.%I enable row level security', t);
    execute format('revoke all on documents.%I from public, anon, authenticated', t);
  end loop;
  for f in select p.oid::regprocedure from pg_proc p where p.pronamespace = 'documents'::regnamespace and p.proname in ('request_signature', 'list_signatures', 'cancel_signature', 'remind_signer', 'open_signature',
      'start_signature_code', 'sign', 'decline_signature', 'claim_signature_mail', 'finish_signature_mail', 'claim_seal', 'begin_seal', 'finish_seal', 'run_signatures') loop
    execute format('revoke all on function %s from public, anon, authenticated', f);
    execute format('grant execute on function %s to service_role', f);
  end loop;
end $$;
revoke all on function private.signature_event, private.signature_state, documents.protect_signature from public, anon, authenticated;
