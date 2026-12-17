-- Barbería demo multi-barbería · Supabase
-- Solo crea objetos con prefijo barb_ (no toca otras tablas ni funciones del proyecto)
create extension if not exists pgcrypto with schema extensions;

create table if not exists public.barb_barberias(
  slug text primary key check (slug ~ '^[a-z0-9-]{2,40}$'),
  nombre text not null check (length(nombre) between 2 and 60),
  lema text not null default 'Tu corte, sin esperar',
  color text not null default '#d7263d' check (color ~ '^#[0-9a-fA-F]{6}$'),
  direccion text not null default '',
  whatsapp text not null default '',
  apertura int not null default 600,
  cierre int not null default 1200,
  cerrados int[] not null default '{0}',
  barberos text[] not null default '{Nico,Lucas}',
  servicios jsonb not null default '[
   {"id":"corte","n":"Corte de cabello","d":45,"p":18000,"t":"Corte a tijera o máquina y perfilado de cejas."},
   {"id":"combo","n":"Corte + barba","d":60,"p":24000,"t":"Corte de cabello, barba con toalla caliente y perfilado."},
   {"id":"barba","n":"Barba","d":30,"p":12000,"t":"Recorte y perfilado de barba con navaja."},
   {"id":"fade","n":"Degradé / fade","d":45,"p":20000,"t":"Degradé bajo, medio o alto, con terminación a navaja."},
   {"id":"nino","n":"Corte niño","d":30,"p":14000,"t":"Para chicos hasta 12 años."},
   {"id":"color","n":"Color / decoloración","d":90,"p":35000,"t":"Color fantasía, platinado o reflejos. Consultar antes."}]'::jsonb,
  pin_hash text not null,
  creado timestamptz not null default now()
);

create table if not exists public.barb_turnos(
  id uuid primary key default gen_random_uuid(),
  barberia text not null references public.barb_barberias(slug) on delete cascade on update cascade,
  fecha date not null,
  ini int not null,
  dur int not null,
  servicio text not null,
  precio int not null,
  barbero text not null,
  nombre text not null,
  apellido text not null,
  cel text not null,
  email text not null default '',
  obs text not null default '',
  estado text not null default 'pendiente' check (estado in ('pendiente','confirmado','completado','cancelado')),
  visto boolean not null default false,
  creado timestamptz not null default now()
);
create index if not exists barb_turnos_idx on public.barb_turnos(barberia, fecha);

create table if not exists public.barb_admin(id int primary key default 1 check (id = 1), master_hash text not null);
create table if not exists public.barb_fallos(id bigserial primary key, clave text not null, ts timestamptz not null default now());
create index if not exists barb_fallos_idx on public.barb_fallos(clave, ts);

alter table public.barb_barberias enable row level security;
alter table public.barb_turnos enable row level security;
alter table public.barb_admin enable row level security;
alter table public.barb_fallos enable row level security;
revoke all on public.barb_barberias, public.barb_turnos, public.barb_admin, public.barb_fallos from anon, authenticated;
revoke all on sequence public.barb_fallos_id_seq from anon, authenticated;

-- ---------- ayudas ----------
create or replace function public.barb_hoy() returns date language sql stable set search_path = '' as
$$ select (now() at time zone 'America/Argentina/Buenos_Aires')::date $$;
create or replace function public.barb_ahora_min() returns int language sql stable set search_path = '' as
$$ select (extract(hour from (now() at time zone 'America/Argentina/Buenos_Aires'))*60 + extract(minute from (now() at time zone 'America/Argentina/Buenos_Aires')))::int $$;

create or replace function public.barb_check(p_clave text, p_ok boolean) returns boolean
language plpgsql security definer set search_path = '' as $$
begin
  if (select count(*) from public.barb_fallos where clave = p_clave and ts > now() - interval '15 minutes') >= 8 then
    return false;
  end if;
  if not p_ok then insert into public.barb_fallos(clave) values (p_clave); end if;
  delete from public.barb_fallos where ts < now() - interval '1 day';
  return p_ok;
end $$;

create or replace function public.barb_pin_ok(p_slug text, p_pin text) returns boolean
language plpgsql security definer set search_path = '' as $$
declare h text;
begin
  select pin_hash into h from public.barb_barberias where slug = p_slug;
  return public.barb_check('pin:' || coalesce(p_slug,''), h is not null and extensions.crypt(coalesce(p_pin,''), h) = h);
end $$;

create or replace function public.barb_master_ok(p_key text) returns boolean
language plpgsql security definer set search_path = '' as $$
declare h text;
begin
  select master_hash into h from public.barb_admin where id = 1;
  return public.barb_check('master', h is not null and extensions.crypt(coalesce(p_key,''), h) = h);
end $$;

create or replace function public.barb_cfg_publica(b public.barb_barberias) returns jsonb language sql stable set search_path = '' as
$$ select jsonb_build_object('slug',b.slug,'nombre',b.nombre,'lema',b.lema,'color',b.color,'direccion',b.direccion,'whatsapp',b.whatsapp,
  'apertura',b.apertura,'cierre',b.cierre,'cerrados',to_jsonb(b.cerrados),'barberos',to_jsonb(b.barberos),'servicios',b.servicios) $$;

-- ---------- cliente ----------
create or replace function public.barb_info(p_slug text) returns jsonb
language sql stable security definer set search_path = '' as
$$ select public.barb_cfg_publica(b) from public.barb_barberias b where b.slug = p_slug $$;

create or replace function public.barb_ocupados(p_slug text, p_desde date, p_hasta date)
returns table(fecha date, barbero text, ini int, dur int)
language sql stable security definer set search_path = '' as
$$ select t.fecha, t.barbero, t.ini, t.dur from public.barb_turnos t
   where t.barberia = p_slug and t.estado <> 'cancelado' and t.fecha between p_desde and least(p_hasta, p_desde + 62) $$;

create or replace function public.barb_reservar(p_slug text, p_fecha date, p_ini int, p_servicio text, p_barbero text,
  p_nombre text, p_apellido text, p_cel text, p_email text default '', p_obs text default '')
returns jsonb language plpgsql security definer set search_path = '' as $$
declare b public.barb_barberias; s jsonb; v_dur int; v_barb text; cand text; t public.barb_turnos; v_cel text;
begin
  select * into b from public.barb_barberias where slug = p_slug;
  if not found then return jsonb_build_object('error','barberia'); end if;
  select x into s from jsonb_array_elements(b.servicios) x where x->>'id' = p_servicio;
  if s is null then return jsonb_build_object('error','servicio'); end if;
  v_dur := (s->>'d')::int;
  v_cel := regexp_replace(coalesce(p_cel,''), '\D', '', 'g');
  if length(trim(coalesce(p_nombre,''))) not between 1 and 40 or length(trim(coalesce(p_apellido,''))) not between 1 and 40
     or length(v_cel) not between 10 and 13 or length(coalesce(p_obs,'')) > 300 or length(coalesce(p_email,'')) > 80 then
    return jsonb_build_object('error','datos');
  end if;
  if p_fecha < public.barb_hoy() or p_fecha > public.barb_hoy() + 60
     or extract(dow from p_fecha)::int = any(b.cerrados)
     or p_ini < b.apertura or p_ini + v_dur > b.cierre
     or (p_fecha = public.barb_hoy() and p_ini < public.barb_ahora_min()) then
    return jsonb_build_object('error','horario');
  end if;
  if (select count(*) from public.barb_turnos where barberia = p_slug and cel = v_cel and estado in ('pendiente','confirmado') and fecha >= public.barb_hoy()) >= 3 then
    return jsonb_build_object('error','limite');
  end if;
  perform pg_advisory_xact_lock(hashtext(p_slug || p_fecha::text));
  foreach cand in array (case when p_barbero = 'Cualquiera' then b.barberos else array[p_barbero] end) loop
    if cand = any(b.barberos) and not exists (select 1 from public.barb_turnos x where x.barberia = p_slug and x.fecha = p_fecha
        and x.barbero = cand and x.estado <> 'cancelado' and p_ini < x.ini + x.dur and x.ini < p_ini + v_dur) then
      v_barb := cand; exit;
    end if;
  end loop;
  if v_barb is null then return jsonb_build_object('error','ocupado'); end if;
  insert into public.barb_turnos(barberia,fecha,ini,dur,servicio,precio,barbero,nombre,apellido,cel,email,obs)
  values (p_slug,p_fecha,p_ini,v_dur,s->>'n',(s->>'p')::int,v_barb,trim(p_nombre),trim(p_apellido),v_cel,trim(coalesce(p_email,'')),trim(coalesce(p_obs,'')))
  returning * into t;
  return jsonb_build_object('ok',true,'turno',to_jsonb(t) - 'barberia');
end $$;

-- ---------- panel del dueño ----------
create or replace function public.barb_panel(p_slug text, p_pin text, p_desde date, p_hasta date) returns jsonb
language plpgsql security definer set search_path = '' as $$
begin
  if not public.barb_pin_ok(p_slug, p_pin) then return jsonb_build_object('error','pin'); end if;
  return jsonb_build_object('ok',true,
    'cfg',(select public.barb_cfg_publica(b) from public.barb_barberias b where b.slug = p_slug),
    'turnos',coalesce((select jsonb_agg(to_jsonb(t) - 'barberia' order by t.fecha, t.ini) from public.barb_turnos t
       where t.barberia = p_slug and t.fecha between p_desde and least(p_hasta, p_desde + 400)),'[]'::jsonb));
end $$;

create or replace function public.barb_estado(p_slug text, p_pin text, p_id uuid, p_estado text) returns jsonb
language plpgsql security definer set search_path = '' as $$
begin
  if not public.barb_pin_ok(p_slug, p_pin) then return jsonb_build_object('error','pin'); end if;
  if p_estado not in ('pendiente','confirmado','completado','cancelado') then return jsonb_build_object('error','estado'); end if;
  update public.barb_turnos set estado = p_estado, visto = true where id = p_id and barberia = p_slug;
  return jsonb_build_object('ok',true);
end $$;

create or replace function public.barb_vistos(p_slug text, p_pin text) returns jsonb
language plpgsql security definer set search_path = '' as $$
begin
  if not public.barb_pin_ok(p_slug, p_pin) then return jsonb_build_object('error','pin'); end if;
  update public.barb_turnos set visto = true where barberia = p_slug and not visto;
  return jsonb_build_object('ok',true);
end $$;

create or replace function public.barb_borrar_turnos(p_slug text, p_pin text) returns jsonb
language plpgsql security definer set search_path = '' as $$
begin
  if not public.barb_pin_ok(p_slug, p_pin) then return jsonb_build_object('error','pin'); end if;
  delete from public.barb_turnos where barberia = p_slug;
  return jsonb_build_object('ok',true);
end $$;

create or replace function public.barb_guardar(p_slug text, p_pin text, p_cfg jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
begin
  if not public.barb_pin_ok(p_slug, p_pin) then return jsonb_build_object('error','pin'); end if;
  update public.barb_barberias set
    nombre = coalesce(nullif(left(trim(p_cfg->>'nombre'),60),''), nombre),
    lema = coalesce(left(p_cfg->>'lema',120), lema),
    color = case when p_cfg->>'color' ~ '^#[0-9a-fA-F]{6}$' then p_cfg->>'color' else color end,
    direccion = coalesce(left(p_cfg->>'direccion',150), direccion),
    whatsapp = coalesce(left(regexp_replace(p_cfg->>'whatsapp','\D','','g'),15), whatsapp),
    apertura = coalesce((p_cfg->>'apertura')::int, apertura),
    cierre = coalesce((p_cfg->>'cierre')::int, cierre),
    cerrados = case when p_cfg ? 'cerrados' then coalesce((select array_agg(x::int) from jsonb_array_elements_text(p_cfg->'cerrados') x), '{}'::int[]) else cerrados end,
    barberos = coalesce((select array_agg(left(trim(x),30)) from jsonb_array_elements_text(p_cfg->'barberos') x where trim(x) <> ''), barberos),
    servicios = case when jsonb_typeof(p_cfg->'servicios') = 'array' and jsonb_array_length(p_cfg->'servicios') between 1 and 30 then p_cfg->'servicios' else servicios end,
    pin_hash = case when length(coalesce(p_cfg->>'pin','')) between 4 and 20 then extensions.crypt(p_cfg->>'pin', extensions.gen_salt('bf')) else pin_hash end
  where slug = p_slug;
  return jsonb_build_object('ok',true);
end $$;

-- ---------- administrador de demos (Fausto) ----------
create or replace function public.barb_listar(p_key text) returns jsonb
language plpgsql security definer set search_path = '' as $$
begin
  if not public.barb_master_ok(p_key) then return jsonb_build_object('error','clave'); end if;
  return jsonb_build_object('ok',true,'barberias',coalesce((select jsonb_agg(jsonb_build_object('slug',b.slug,'nombre',b.nombre,'color',b.color,
     'turnos',(select count(*) from public.barb_turnos t where t.barberia = b.slug)) order by b.creado desc) from public.barb_barberias b),'[]'::jsonb));
end $$;

create or replace function public.barb_crear(p_key text, p_slug text, p_nombre text, p_color text, p_whatsapp text, p_pin text) returns jsonb
language plpgsql security definer set search_path = '' as $$
begin
  if not public.barb_master_ok(p_key) then return jsonb_build_object('error','clave'); end if;
  if p_slug !~ '^[a-z0-9-]{2,40}$' then return jsonb_build_object('error','slug'); end if;
  if exists (select 1 from public.barb_barberias where slug = p_slug) then return jsonb_build_object('error','existe'); end if;
  if length(coalesce(p_pin,'')) not between 4 and 20 then return jsonb_build_object('error','pin'); end if;
  insert into public.barb_barberias(slug,nombre,color,whatsapp,pin_hash)
  values (p_slug, left(trim(p_nombre),60), case when p_color ~ '^#[0-9a-fA-F]{6}$' then p_color else '#d7263d' end,
          left(regexp_replace(coalesce(p_whatsapp,''),'\D','','g'),15), extensions.crypt(p_pin, extensions.gen_salt('bf')));
  return jsonb_build_object('ok',true);
end $$;

create or replace function public.barb_eliminar(p_key text, p_slug text) returns jsonb
language plpgsql security definer set search_path = '' as $$
begin
  if not public.barb_master_ok(p_key) then return jsonb_build_object('error','clave'); end if;
  delete from public.barb_barberias where slug = p_slug;
  return jsonb_build_object('ok',true);
end $$;

-- ---------- permisos (solo funciones barb_) ----------
do $$ declare f text; begin
  for f in select p.oid::regprocedure::text from pg_proc p join pg_namespace n on n.oid = p.pronamespace
           where n.nspname = 'public' and p.proname like 'barb\_%' loop
    execute 'revoke execute on function ' || f || ' from anon, authenticated, public';
  end loop;
end $$;
grant execute on function public.barb_info(text), public.barb_ocupados(text,date,date),
  public.barb_reservar(text,date,int,text,text,text,text,text,text,text),
  public.barb_panel(text,text,date,date), public.barb_estado(text,text,uuid,text), public.barb_vistos(text,text),
  public.barb_borrar_turnos(text,text), public.barb_guardar(text,text,jsonb),
  public.barb_listar(text), public.barb_crear(text,text,text,text,text,text), public.barb_eliminar(text,text)
to anon, authenticated;

-- ---------- datos iniciales ----------
insert into public.barb_admin(id, master_hash) values (1, extensions.crypt('CAMBIAR-ESTA-CLAVE', extensions.gen_salt('bf')))
  on conflict (id) do nothing;
insert into public.barb_barberias(slug, nombre, whatsapp, direccion, pin_hash)
  values ('demo', 'Barbería demo', '5492944242906', 'Dirección de ejemplo 123, San Martín de los Andes', extensions.crypt('1234', extensions.gen_salt('bf')))
  on conflict (slug) do nothing;
