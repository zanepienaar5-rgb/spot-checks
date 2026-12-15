-- Spot Check Board: run this once in the database (Supabase > SQL Editor > paste > Run).
-- Nothing in "spot" can be read directly. The app can only use the functions below,
-- and each one checks the person's own key and what that person may do.
begin;
create schema if not exists spot;
revoke all on schema spot from public;
create table if not exists spot.teams(id uuid primary key default gen_random_uuid(),name text not null,edit_code text not null unique,look_code text not null unique,rev bigint not null default 1,created_at timestamptz not null default now());
create table if not exists spot.members(id uuid primary key default gen_random_uuid(),team uuid not null references spot.teams on delete cascade,name text not null,role text not null check(role in('admin','edit','look')),key_hash bytea not null unique,seen timestamptz not null default now());
create table if not exists spot.docs(team uuid not null references spot.teams on delete cascade,kind text not null check(kind in('machines','checks','defects','meta')),id text not null,data jsonb not null,primary key(team,kind,id));
create index if not exists members_team on spot.members(team);
alter table spot.teams enable row level security;alter table spot.members enable row level security;alter table spot.docs enable row level security;

create or replace function spot.code() returns text language sql volatile set search_path='' as $$
 select string_agg(substr('ABCDEFGHJKMNPQRSTUVWXYZ23456789',1+(get_byte(b,i)%31),1)||case when i=4 then '-' else '' end,'' order by i)
 from (select decode(replace(gen_random_uuid()::text,'-',''),'hex') b) x,generate_series(0,11) i where i not in(6,8) $$;
create or replace function spot.who(k text,need text) returns spot.members language plpgsql volatile set search_path='' as $$
declare m spot.members;begin
 select * into m from spot.members where key_hash=sha256(convert_to(coalesce(k,''),'UTF8'));
 if not found then raise exception 'NOT_IN';end if;
 if (need='edit' and m.role='look') or (need='admin' and m.role<>'admin') then raise exception 'LOOK_ONLY';end if;
 return m;end $$;
create or replace function spot.enter(t uuid,nm text,r text) returns text language plpgsql volatile set search_path='' as $$
declare k text:=replace(gen_random_uuid()::text||gen_random_uuid()::text,'-','');begin
 if length(trim(coalesce(nm,'')))<1 or length(nm)>60 then raise exception 'BAD_NAME';end if;
 if (select count(*) from spot.members where team=t)>=300 then raise exception 'FULL';end if;
 insert into spot.members(team,name,role,key_hash) values(t,trim(nm),r,sha256(convert_to(k,'UTF8')));return k;end $$;

create or replace function public.sc_create(team_name text,my_name text) returns json language plpgsql security definer set search_path='' as $$
declare t uuid;begin
 if length(trim(coalesce(team_name,'')))<1 or length(team_name)>60 then raise exception 'BAD_NAME';end if;
 if (select count(*) from spot.teams where created_at>now()-interval '1 day')>=30 then raise exception 'BUSY';end if;
 insert into spot.teams(name,edit_code,look_code) values(trim(team_name),spot.code(),spot.code()) returning id into t;
 insert into spot.docs values(t,'meta','round',jsonb_build_object('start',to_char(now() at time zone 'Africa/Johannesburg','YYYY-MM-DD')));
 return json_build_object('key',spot.enter(t,my_name,'admin'));end $$;
create or replace function public.sc_join(code text,my_name text) returns json language plpgsql security definer set search_path='' as $$
declare t spot.teams;c text:=upper(regexp_replace(coalesce(code,''),'[^A-Za-z0-9]','','g'));begin
 c:=substr(c,1,5)||'-'||substr(c,6);
 select * into t from spot.teams where edit_code=c or look_code=c;
 if not found then raise exception 'BAD_CODE';end if;
 return json_build_object('key',spot.enter(t.id,my_name,case when t.edit_code=c then 'edit' else 'look' end));end $$;
create or replace function public.sc_board(k text,have bigint) returns json language plpgsql security definer set search_path='' as $$
declare m spot.members:=spot.who(k,'look');t spot.teams;begin
 select * into t from spot.teams where id=m.team;
 if m.seen<now()-interval '1 hour' then update spot.members set seen=now() where id=m.id;end if;
 if t.rev=have then return json_build_object('rev',t.rev,'same',true);end if;
 return json_build_object('rev',t.rev,'team',t.name,'me',m.name,'role',m.role,'docs',(select coalesce(json_agg(json_build_object('kind',d.kind,'id',d.id,'data',d.data)),'[]') from spot.docs d where d.team=m.team));end $$;
-- ops: [{"op":"set|patch|delete","kind":"defects","id":"x","data":{}}], all or nothing
create or replace function public.sc_save(k text,ops jsonb) returns json language plpgsql security definer set search_path='' as $$
declare m spot.members:=spot.who(k,'edit');o jsonb;r bigint;begin
 if jsonb_typeof(ops)<>'array' or jsonb_array_length(ops)>1000 or length(ops::text)>2000000 then raise exception 'TOO_BIG';end if;
 update spot.teams set rev=rev+1 where id=m.team returning rev into r;
 for o in select * from jsonb_array_elements(ops) loop
  if coalesce(o->>'id','')!~'^[A-Za-z0-9_-]{1,80}$' or (o->>'op'<>'delete' and (jsonb_typeof(o->'data') is distinct from 'object' or length(o->>'data')>20000)) then raise exception 'BAD_ITEM';end if;
  if o->>'op'='set' then insert into spot.docs values(m.team,o->>'kind',o->>'id',(o->'data')||jsonb_build_object('who',m.name)) on conflict(team,kind,id) do update set data=excluded.data;
  elsif o->>'op'='patch' then update spot.docs set data=data||(o->'data')||jsonb_build_object('who',m.name) where team=m.team and kind=o->>'kind' and id=o->>'id';
  elsif o->>'op'='delete' then delete from spot.docs where team=m.team and kind=o->>'kind' and id=o->>'id';
   if o->>'kind'='machines' then delete from spot.docs where team=m.team and kind in('checks','defects') and data->>'machine'=o->>'id';end if;
  else raise exception 'BAD_ITEM';end if;
 end loop;
 if (select count(*) from spot.docs where team=m.team)>6000 then raise exception 'FULL';end if;
 return json_build_object('rev',r);end $$;
create or replace function public.sc_people(k text) returns json language plpgsql security definer set search_path='' as $$
declare m spot.members:=spot.who(k,'admin');begin
 return json_build_object('me',m.id,'edit',(select edit_code from spot.teams where id=m.team),'look',(select look_code from spot.teams where id=m.team),'people',(select json_agg(json_build_object('id',id,'name',name,'role',role,'seen',seen) order by name) from spot.members where team=m.team));end $$;
create or replace function public.sc_manage(k text,act text,target uuid default null,val text default null) returns json language plpgsql security definer set search_path='' as $$
declare m spot.members:=spot.who(k,'admin');begin
 if act='codes' then update spot.teams set edit_code=spot.code(),look_code=spot.code() where id=m.team;
 elsif act='remove' and target<>m.id then delete from spot.members where id=target and team=m.team;
 elsif act='role' and target<>m.id and val in('admin','edit','look') then update spot.members set role=val where id=target and team=m.team;update spot.teams set rev=rev+1 where id=m.team;
 elsif act='rename' and length(trim(coalesce(val,''))) between 1 and 60 then update spot.teams set name=trim(val),rev=rev+1 where id=m.team;
 else raise exception 'BAD_ITEM';end if;
 return public.sc_people(k);end $$;
do $$declare f text;begin
 for f in select p.oid::regprocedure::text from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='spot' or (n.nspname='public' and p.proname like 'sc\_%') loop
  execute 'revoke all on function '||f||' from public';
  if f not like 'spot.%' then execute 'grant execute on function '||f||' to anon';end if;end loop;end $$;
commit;
notify pgrst,'reload schema';
