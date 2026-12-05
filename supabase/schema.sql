-- Gold Standard Awards: schema, row-level security and RPCs.
-- All objects are prefixed aw_ so they can share a project with other apps.

create table if not exists aw_events (
  id uuid primary key default gen_random_uuid(),
  code text unique not null,
  host_id uuid not null,
  name text not null,
  date date not null default current_date,
  stage text not null default 'setup' check (stage in ('setup','nominate','vote','done')),
  cats jsonb not null default '[]',
  people jsonb not null default '[]',
  nominees jsonb not null default '{}',
  removed jsonb not null default '[]',
  lifetime jsonb,
  created_at timestamptz not null default now()
);
create table if not exists aw_results (
  event_id uuid primary key references aw_events(id) on delete cascade,
  data jsonb not null,
  shown int not null default 0
);
create table if not exists aw_claims (
  event_id uuid references aw_events(id) on delete cascade,
  user_id uuid,
  name text not null,
  primary key (event_id, user_id),
  unique (event_id, name)
);
create table if not exists aw_noms (
  event_id uuid references aw_events(id) on delete cascade,
  user_id uuid,
  cat_id text,
  to_name text not null,
  reason text not null,
  primary key (event_id, user_id, cat_id)
);
create table if not exists aw_voted (
  event_id uuid references aw_events(id) on delete cascade,
  user_id uuid,
  primary key (event_id, user_id)
);
-- Ballots carry no user id and no timestamp, so they cannot be tied to a voter.
create table if not exists aw_ballots (
  id uuid primary key default gen_random_uuid(),
  event_id uuid not null references aw_events(id) on delete cascade,
  choices jsonb not null
);

alter table aw_events  enable row level security;
alter table aw_results enable row level security;
alter table aw_claims  enable row level security;
alter table aw_noms    enable row level security;
alter table aw_voted   enable row level security;
alter table aw_ballots enable row level security;

create or replace function aw_is_host(eid uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from aw_events where id = eid and host_id = auth.uid());
$$;

create or replace function aw_is_anon() returns boolean
language sql stable as $$ select coalesce((auth.jwt() ->> 'is_anonymous')::boolean, false); $$;

drop policy if exists aw_events_host on aw_events;
create policy aw_events_host on aw_events for all to authenticated
  using (host_id = auth.uid())
  with check (host_id = auth.uid() and not aw_is_anon());

drop policy if exists aw_results_host on aw_results;
create policy aw_results_host on aw_results for all to authenticated
  using (aw_is_host(event_id)) with check (aw_is_host(event_id));

drop policy if exists aw_claims_read on aw_claims;
create policy aw_claims_read on aw_claims for select to authenticated
  using (aw_is_host(event_id) or user_id = auth.uid());
drop policy if exists aw_noms_read on aw_noms;
create policy aw_noms_read on aw_noms for select to authenticated
  using (aw_is_host(event_id) or user_id = auth.uid());
drop policy if exists aw_voted_read on aw_voted;
create policy aw_voted_read on aw_voted for select to authenticated
  using (aw_is_host(event_id) or user_id = auth.uid());
drop policy if exists aw_ballots_read on aw_ballots;
create policy aw_ballots_read on aw_ballots for select to authenticated
  using (aw_is_host(event_id));

-- Create an event (hosts only: signed in with email, not anonymous).
create or replace function aw_create_event(p_name text, p_date date, p_cats jsonb, p_people jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare c text; e aw_events;
begin
  if auth.uid() is null or aw_is_anon() then raise exception 'Sign in as a host first'; end if;
  loop
    c := upper(substr(md5(random()::text || clock_timestamp()::text), 1, 6));
    exit when not exists (select 1 from aw_events where code = c);
  end loop;
  insert into aw_events(code, host_id, name, date, cats, people)
  values (c, auth.uid(), left(p_name, 60), coalesce(p_date, current_date), coalesce(p_cats, '[]'), coalesce(p_people, '[]'))
  returning * into e;
  return jsonb_build_object('id', e.id, 'code', e.code);
end $$;

-- One call returns everything a person (or the host) is allowed to see.
create or replace function aw_get_event(p_code text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare e aw_events; r aw_results; me text; host boolean; vis_order jsonb; res jsonb; out jsonb;
begin
  if auth.uid() is null then raise exception 'Not signed in'; end if;
  select * into e from aw_events where code = upper(trim(p_code));
  if not found then return null; end if;
  host := (e.host_id = auth.uid());
  select * into r from aw_results where event_id = e.id;
  if found then
    if host then
      res := jsonb_build_object('shown', r.shown, 'order', r.data->'order', 'cats', r.data->'cats');
    else
      vis_order := coalesce((select jsonb_agg(el order by i) from jsonb_array_elements_text(r.data->'order') with ordinality t(el, i) where i <= r.shown), '[]'::jsonb);
      res := jsonb_build_object('shown', r.shown, 'order', vis_order,
        'cats', coalesce((select jsonb_object_agg(je.key, je.value) from jsonb_each(r.data->'cats') je where je.key in (select jsonb_array_elements_text(vis_order))), '{}'::jsonb));
    end if;
  end if;
  select name into me from aw_claims where event_id = e.id and user_id = auth.uid();
  out := jsonb_build_object(
    'id', e.id, 'code', e.code, 'name', e.name, 'date', e.date, 'stage', e.stage,
    'cats', e.cats, 'people', e.people, 'nominees', e.nominees, 'is_host', host,
    'taken', coalesce((select jsonb_agg(name) from aw_claims where event_id = e.id), '[]'::jsonb),
    'me', me,
    'mine', coalesce((select jsonb_object_agg(cat_id, jsonb_build_object('to', to_name, 'reason', reason)) from aw_noms where event_id = e.id and user_id = auth.uid()), '{}'::jsonb),
    'voted', exists (select 1 from aw_voted where event_id = e.id and user_id = auth.uid()),
    'results', res);
  if host then out := out || jsonb_build_object('removed', e.removed, 'lifetime', e.lifetime); end if;
  return out;
end $$;

create or replace function aw_claim(p_event uuid, p_name text) returns void
language plpgsql security definer set search_path = public as $$
declare e aw_events;
begin
  if auth.uid() is null then raise exception 'Not signed in'; end if;
  select * into e from aw_events where id = p_event;
  if not found or e.stage = 'setup' then raise exception 'Event is not open yet'; end if;
  if not (e.people ? p_name) then raise exception 'Unknown name'; end if;
  if exists (select 1 from aw_voted where event_id = p_event and user_id = auth.uid()) then raise exception 'You have already voted'; end if;
  delete from aw_claims where event_id = p_event and user_id = auth.uid();
  begin
    insert into aw_claims(event_id, user_id, name) values (p_event, auth.uid(), p_name);
  exception when unique_violation then raise exception 'That name was just taken';
  end;
end $$;

create or replace function aw_unclaim(p_event uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  if exists (select 1 from aw_voted where event_id = p_event and user_id = auth.uid()) then raise exception 'You have already voted'; end if;
  delete from aw_claims where event_id = p_event and user_id = auth.uid();
end $$;

create or replace function aw_save_nom(p_event uuid, p_cat text, p_to text, p_reason text) returns void
language plpgsql security definer set search_path = public as $$
declare e aw_events; me text;
begin
  select * into e from aw_events where id = p_event;
  if not found or e.stage <> 'nominate' then raise exception 'Nominations are not open'; end if;
  select name into me from aw_claims where event_id = p_event and user_id = auth.uid();
  if me is null then raise exception 'Pick your name first'; end if;
  if not exists (select 1 from jsonb_array_elements(e.cats) c where c->>'id' = p_cat) then raise exception 'Unknown category'; end if;
  if not (e.people ? p_to) then raise exception 'Unknown nominee'; end if;
  if p_to = me then raise exception 'No self-nominations'; end if;
  if length(trim(coalesce(p_reason, ''))) = 0 then raise exception 'Add a reason'; end if;
  insert into aw_noms(event_id, user_id, cat_id, to_name, reason)
  values (p_event, auth.uid(), p_cat, p_to, left(trim(p_reason), 140))
  on conflict (event_id, user_id, cat_id) do update set to_name = excluded.to_name, reason = excluded.reason;
end $$;

create or replace function aw_cast_vote(p_event uuid, p_choices jsonb) returns void
language plpgsql security definer set search_path = public as $$
declare e aw_events; me text; k text; v text; clean jsonb := '{}'::jsonb;
begin
  select * into e from aw_events where id = p_event;
  if not found or e.stage <> 'vote' then raise exception 'Voting is not open'; end if;
  select name into me from aw_claims where event_id = p_event and user_id = auth.uid();
  if me is null then raise exception 'Pick your name first'; end if;
  begin
    insert into aw_voted(event_id, user_id) values (p_event, auth.uid());
  exception when unique_violation then raise exception 'You have already voted';
  end;
  for k, v in select key, value from jsonb_each_text(coalesce(p_choices, '{}'::jsonb)) loop
    if not ((e.nominees -> k) ? v) then raise exception 'Invalid choice'; end if;
    if v = me then raise exception 'You cannot vote for yourself'; end if;
    clean := clean || jsonb_build_object(k, v);
  end loop;
  insert into aw_ballots(event_id, choices) values (p_event, clean);
end $$;

revoke all on function aw_create_event(text, date, jsonb, jsonb), aw_get_event(text), aw_claim(uuid, text), aw_unclaim(uuid),
  aw_save_nom(uuid, text, text, text), aw_cast_vote(uuid, jsonb), aw_is_host(uuid) from public, anon;
grant execute on function aw_create_event(text, date, jsonb, jsonb), aw_get_event(text), aw_claim(uuid, text), aw_unclaim(uuid),
  aw_save_nom(uuid, text, text, text), aw_cast_vote(uuid, jsonb), aw_is_host(uuid) to authenticated;
