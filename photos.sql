-- Spot Check Board: photos on defects. Run once, after setup.sql. Safe to run again.
begin;
create table if not exists spot.photos(id uuid primary key default gen_random_uuid(),team uuid not null,kind text not null default 'defects' check(kind='defects'),defect text not null,img bytea not null,who text not null,at timestamptz not null default now(),foreign key(team,kind,defect) references spot.docs(team,kind,id) on delete cascade);
create index if not exists photos_defect on spot.photos(team,kind,defect);
alter table spot.photos enable row level security;
create or replace function spot.photo_sync(t uuid,d text) returns void language plpgsql volatile set search_path='' as $$
begin
 update spot.docs set data=data||jsonb_build_object('photos',(select coalesce(jsonb_agg(p.id order by p.at),'[]') from spot.photos p where p.team=t and p.defect=d)) where team=t and kind='defects' and id=d;
 update spot.teams set rev=rev+1 where id=t;end $$;
create or replace function public.sc_photo_add(k text,defect_id text,img text) returns json language plpgsql security definer set search_path='' as $$
declare m spot.members:=spot.who(k,'edit');p uuid;b bytea;begin
 if length(coalesce(img,''))<100 or length(img)>420000 or left(img,23)<>'data:image/jpeg;base64,' then raise exception 'BAD_PHOTO';end if;
 begin b:=decode(substr(img,24),'base64');exception when others then raise exception 'BAD_PHOTO';end;
 if substring(b from 1 for 3)<>'\xffd8ff'::bytea then raise exception 'BAD_PHOTO';end if;
 perform 1 from spot.docs where team=m.team and kind='defects' and id=defect_id for update;
 if not found then raise exception 'BAD_ITEM';end if;
 if (select count(*) from spot.photos x where x.team=m.team and x.defect=defect_id)>=6 then raise exception 'SIX';end if;
 if pg_total_relation_size('spot.photos')>380000000 then raise exception 'PHOTOS_FULL';end if;
 insert into spot.photos(team,defect,img,who) values(m.team,defect_id,b,m.name) returning id into p;
 perform spot.photo_sync(m.team,defect_id);return json_build_object('id',p);end $$;
create or replace function public.sc_photo(k text,photo uuid) returns json language plpgsql security definer set search_path='' as $$
declare m spot.members:=spot.who(k,'look');r json;begin
 select json_build_object('img','data:image/jpeg;base64,'||translate(encode(p.img,'base64'),E'\n',''),'who',p.who,'at',p.at) into r from spot.photos p where p.id=photo and p.team=m.team;
 if r is null then raise exception 'BAD_ITEM';end if;return r;end $$;
create or replace function public.sc_photo_del(k text,photo uuid) returns json language plpgsql security definer set search_path='' as $$
declare m spot.members:=spot.who(k,'edit');d text;begin
 delete from spot.photos where id=photo and team=m.team returning defect into d;
 if d is not null then perform spot.photo_sync(m.team,d);end if;return json_build_object('ok',true);end $$;
revoke all on function spot.photo_sync(uuid,text),public.sc_photo_add(text,text,text),public.sc_photo(text,uuid),public.sc_photo_del(text,uuid) from public;
grant execute on function public.sc_photo_add(text,text,text),public.sc_photo(text,uuid),public.sc_photo_del(text,uuid) to anon;
commit;
notify pgrst,'reload schema';
