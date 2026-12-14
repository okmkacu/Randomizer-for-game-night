-- Game night teams. Run once in Supabase > SQL Editor.
-- FIRST change the password on the line marked CHANGE ME.

create extension if not exists pgcrypto with schema extensions;

create table if not exists gn_event (
  id int primary key default 1 check (id = 1),
  is_open boolean not null default true,
  pass_hash text not null
);
alter table gn_event add column if not exists revealed boolean not null default false;
create table if not exists gn_players (
  id uuid primary key default gen_random_uuid(),
  token uuid not null unique default gen_random_uuid(),
  name text not null,
  team int,
  created_at timestamptz not null default now()
);
create unique index if not exists gn_players_name on gn_players (lower(name));

insert into gn_event (id, pass_hash)
values (1, extensions.crypt('CHANGE ME', extensions.gen_salt('bf')))  -- CHANGE ME
on conflict (id) do update set pass_hash = excluded.pass_hash;

-- No direct table access: everything goes through the functions below.
alter table gn_event enable row level security;
alter table gn_players enable row level security;

create or replace function gn_check(p_pass text) returns void
language plpgsql security definer set search_path = public, extensions as $$
begin
  if not exists (select 1 from gn_event where pass_hash = crypt(p_pass, pass_hash)) then
    raise exception 'Wrong password';
  end if;
end $$;

create or replace function gn_join(p_name text) returns uuid
language plpgsql security definer set search_path = public as $$
declare
  v_name text := btrim(regexp_replace(coalesce(p_name,''), '\s+', ' ', 'g'));
  v_open boolean;
  v_token uuid;
begin
  -- share lock: closing sign-up waits for joins already in progress
  select is_open into v_open from gn_event where id = 1 for share;
  if not v_open then raise exception 'Sign-up is closed'; end if;
  if char_length(v_name) < 2 or char_length(v_name) > 30 then
    raise exception 'Name must be 2 to 30 characters';
  end if;
  insert into gn_players (name) values (v_name) returning token into v_token;
  return v_token;
exception when unique_violation then
  raise exception 'That name is taken, add your father''s name';
end $$;

create or replace function gn_me(p_token uuid) returns json
language sql security definer set search_path = public as $$
  select json_build_object(
    'name', p.name,
    'open', e.is_open,
    'team', case when e.revealed then p.team end,
    'mates', (select coalesce(json_agg(m.name order by m.name), '[]'::json)
              from gn_players m where e.revealed and m.team = p.team))
  from gn_players p, gn_event e where p.token = p_token
$$;

create or replace function gn_status() returns json
language sql security definer set search_path = public as $$
  select json_build_object('open', is_open) from gn_event where id = 1
$$;

create or replace function gn_admin_state(p_pass text) returns json
language plpgsql security definer set search_path = public as $$
begin
  perform gn_check(p_pass);
  return json_build_object(
    'open', (select is_open from gn_event where id = 1),
    'revealed', (select revealed from gn_event where id = 1),
    'players', (select coalesce(json_agg(json_build_object('id', id, 'name', name, 'team', team)
                order by created_at), '[]'::json) from gn_players));
end $$;

create or replace function gn_set_open(p_pass text, p_open boolean) returns void
language plpgsql security definer set search_path = public as $$
begin
  perform gn_check(p_pass);
  update gn_event set is_open = p_open where id = 1;
  if p_open then
    update gn_players set team = null where id is not null;
    update gn_event set revealed = false where id = 1;
  end if;
end $$;

-- p_mode: 'teams' = how many teams, 'size' = max members per team
create or replace function gn_generate(p_pass text, p_mode text, p_value int) returns void
language plpgsql security definer set search_path = public as $$
declare
  v_open boolean;
  n int;
  k int;
begin
  perform gn_check(p_pass);
  select is_open into v_open from gn_event where id = 1 for update;
  if v_open then raise exception 'Close sign-up first'; end if;
  select count(*) into n from gn_players;
  if n = 0 then raise exception 'Nobody has signed up'; end if;
  if p_value is null or p_value < 1 then raise exception 'Enter a number, 1 or more'; end if;
  if p_mode = 'teams' then
    if p_value > n then raise exception 'Only % players signed up', n; end if;
    k := p_value;
  elsif p_mode = 'size' then
    k := ceil(n::numeric / p_value);
  else
    raise exception 'Unknown mode';
  end if;
  update gn_event set revealed = false where id = 1;
  update gn_players p set team = s.team
  from (select id, ((row_number() over (order by random()) - 1) % k) + 1 as team
        from gn_players) s
  where p.id = s.id;
end $$;

create or replace function gn_remove(p_pass text, p_id uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  perform gn_check(p_pass);
  delete from gn_players where id = p_id;
end $$;

create or replace function gn_reset(p_pass text) returns void
language plpgsql security definer set search_path = public as $$
begin
  perform gn_check(p_pass);
  delete from gn_players where id is not null;
  update gn_event set is_open = true, revealed = false where id = 1;
end $$;

create or replace function gn_add(p_pass text, p_name text) returns void
language plpgsql security definer set search_path = public as $$
declare
  v_name text := btrim(regexp_replace(coalesce(p_name,''), '\s+', ' ', 'g'));
  v_team int;
begin
  perform gn_check(p_pass);
  perform 1 from gn_event where id = 1 for update;
  if char_length(v_name) < 2 or char_length(v_name) > 30 then
    raise exception 'Name must be 2 to 30 characters';
  end if;
  -- if teams already exist, the late player goes to the smallest one
  select team into v_team from gn_players where team is not null
    group by team order by count(*), team limit 1;
  insert into gn_players (name, team) values (v_name, v_team);
exception when unique_violation then
  raise exception 'That name is already on the list';
end $$;

create or replace function gn_show(p_pass text, p_show boolean) returns void
language plpgsql security definer set search_path = public as $$
begin
  perform gn_check(p_pass);
  if p_show and not exists (select 1 from gn_players where team is not null) then
    raise exception 'Generate teams first';
  end if;
  update gn_event set revealed = p_show where id = 1;
end $$;

-- public, read only: what the projector shows
create or replace function gn_display() returns json
language sql security definer set search_path = public as $$
  select json_build_object(
    'open', e.is_open,
    'names', (select coalesce(json_agg(name order by created_at), '[]'::json) from gn_players),
    'teams', case when e.revealed then
      (select json_agg(json_build_object('team', t.team, 'names', t.names) order by t.team)
       from (select team, json_agg(name order by name) as names
             from gn_players where team is not null group by team) t) end)
  from gn_event e where e.id = 1
$$;

revoke execute on function gn_check(text) from public, anon, authenticated;
