-- 25 · Km y horómetro al inicio y al fin de jornada + control de combustible (tanque lleno y tanqueos)
-- Se puede ejecutar más de una vez. APLICAR EN DOMINGO (modifica api_core y la pantalla del chofer).
--
-- Qué hace:
--  1) placas.capacidad_tanque (galones) y la carga de las capacidades conocidas (JAC HFC 4255, Shacman, JAC HFC 4250).
--  2) jornadas.tanque_lleno: lo que el chofer confirma al iniciar (true = recibió la unidad con el tanque lleno).
--  3) tanqueos: un registro por cada vez que el chofer carga combustible (galones, costo total, si llenó el tanque).
--  4) f_turno_iniciar: ahora exige y guarda km y horómetro de inicio y si el tanque está lleno.
--  5) f_jornada_finalizar (nueva): exige y guarda km y horómetro de cierre y cierra la jornada.
--  6) f_tanqueo (nueva) y lec_ref (nueva: última lectura de una placa, para validar en la app).
--  7) api_core: api_jornadaFinalizar usa f_jornada_finalizar; se agregan api_tanqueo y api_lecturaRef.
-- Datos compartidos que toca (avisar para actualizar el contexto común): placas.capacidad_tanque, jornadas.tanque_lleno, tabla tanqueos.
-- Rollback: ver 25-km-horometro-combustible-rollback.sql

alter table placas   add column if not exists capacidad_tanque numeric;
alter table jornadas add column if not exists tanque_lleno boolean;

-- Capacidades de tanque (galones) según el cuadro de flota
update placas set capacidad_tanque = 132.27
 where capacidad_tanque is null and upper(trim(placa)) in ('GBO8118','GBO8119','GBO8120','GBO8121','GBO8122');   -- JAC HFC 4255
update placas set capacidad_tanque = 235
 where capacidad_tanque is null and upper(trim(placa)) in ('GBP3035','GBP3036','GBP3038','GBP3039','GBP5897','GBP5898','GBP5899','GBP5900','GBP5901','GBP5902');   -- Shacman
update placas set capacidad_tanque = 105.82
 where capacidad_tanque is null and upper(trim(placa)) in ('GBO7860','GBO7862','GBO7866','GBO7867');   -- JAC HFC 4250 (porteo TPG)

create table if not exists tanqueos (
  id         text primary key default nuevo_id(),
  creado     timestamptz not null default now(),
  jornada_id text not null default '',
  chofer_id  text not null default '', chofer text not null default '',
  proyecto   text not null default '',
  turno      text not null default '',
  placa_id   text not null default '', placa text not null default '',
  galones    numeric not null check (galones > 0),
  costo      numeric not null check (costo > 0),
  lleno      boolean not null default true
);
create index if not exists tanqueos_placa  on tanqueos (placa, creado);
create index if not exists tanqueos_creado on tanqueos (creado);
alter table tanqueos enable row level security;
revoke all on tanqueos from anon, authenticated;

-- Número escrito por el chofer (acepta coma o punto). Obligatorio, solo dígitos y con un tope razonable.
create or replace function lec_num(v jsonb, nombre text, mx numeric) returns numeric language plpgsql immutable set search_path to 'public', 'extensions' as $$
declare t text := replace(trim(coalesce(v #>> '{}', '')), ',', '.');
begin
  if t = '' then perform e('Escribe ' || nombre || '.'); end if;
  if t !~ '^[0-9]+(\.[0-9]+)?$' then perform e(nombre || ' no es un número válido.'); end if;
  if t::numeric > mx then perform e(nombre || ' es demasiado alto. Revísalo.'); end if;
  return t::numeric;
end $$;

-- Última lectura registrada de una placa (la del cierre si existe, si no la del inicio): {km, hor} o null
create or replace function lec_ref(p_placa text) returns jsonb language sql stable set search_path to 'public', 'extensions' as $$
  select coalesce((select jsonb_build_object('km', y.km, 'hor', y.hor) from (
    select x.km, x.hor from (
      select km_ini km, hor_ini hor, inicio t, 0 ord from jornadas where placa = p_placa and km_ini is not null and hor_ini is not null
      union all
      select km_fin, hor_fin, fin, 1 from jornadas where placa = p_placa and km_fin is not null and hor_fin is not null and fin is not null) x
    order by x.t desc, x.ord desc limit 1) y), 'null'::jsonb) $$;

-- Inicio de jornada: a = [chofer, pin, checklist, novedad, km, horómetro, tanque lleno]
create or replace function f_turno_iniciar(a jsonb) returns jsonb language plpgsql set search_path to 'public', 'extensions' as $$
declare cid text := a ->> 0; c choferes := chk(a ->> 0, a ->> 1); ck text; nov text := left(trim(coalesce(a ->> 3, '')), 300); t viajes;
        v_km numeric; v_hor numeric; v_lleno boolean; ref jsonb; jid text;
begin
  ck := checklist_txt(a -> 2, nov);
  select * into t from viajes where chofer_id = cid and estado = 'activo' and paso = 0 order by creado desc limit 1;
  if t.id is null then perform e('Despacho aún no te asignó una unidad.'); end if;
  if a -> 4 is null then perform e('Hay una versión nueva de la app. Cierra y vuelve a abrirla.'); end if;
  v_km  := lec_num(a -> 4, 'el kilometraje', 3000000);
  v_hor := lec_num(a -> 5, 'el horómetro', 300000);
  v_lleno := coalesce((a ->> 6)::boolean, false);
  ref := lec_ref(t.placa);
  if jsonb_typeof(ref) = 'object' then
    if v_km  < (ref ->> 'km')::numeric  then perform e('El kilometraje no puede ser menor a '  || round((ref ->> 'km')::numeric)  || ' km (última lectura de la unidad).'); end if;
    if v_hor < (ref ->> 'hor')::numeric then perform e('El horómetro no puede ser menor a ' || (ref ->> 'hor') || ' h (última lectura de la unidad).'); end if;
  end if;
  perform jornada_abrir(cid, c.nombre, t.placa_id, t.placa, t.proyecto, 'directo', '', ck, nov);
  jid := (jornada_activa(cid)).id;
  update jornadas set km_ini = v_km, hor_ini = v_hor, tanque_lleno = v_lleno where id = jid;
  return driver_state(cid);
end $$;

-- Fin de jornada del chofer: a = [chofer, pin, km, horómetro]
create or replace function f_jornada_finalizar(a jsonb) returns void language plpgsql set search_path to 'public', 'extensions' as $$
declare j jornadas := jornada_activa(a ->> 0); v_km numeric; v_hor numeric;
begin
  if j.id is null then return; end if;   -- no hay jornada activa: nada que cerrar
  if a -> 2 is null then perform e('Hay una versión nueva de la app. Cierra y vuelve a abrirla.'); end if;
  v_km  := lec_num(a -> 2, 'el kilometraje de cierre', 3000000);
  v_hor := lec_num(a -> 3, 'el horómetro de cierre', 300000);
  if j.km_ini  is not null and v_km  < j.km_ini  then perform e('El kilometraje de cierre no puede ser menor al de inicio (' || round(j.km_ini) || ' km).'); end if;
  if j.hor_ini is not null and v_hor < j.hor_ini then perform e('El horómetro de cierre no puede ser menor al de inicio (' || j.hor_ini || ' h).'); end if;
  perform f_jornada_cerrar(j.id);   -- si hay una parada abierta falla y no se guarda nada
  update jornadas set km_fin = v_km, hor_fin = v_hor where id = j.id;
end $$;

-- Tanqueo: a = [chofer, pin, galones, costo total, llenó el tanque]
create or replace function f_tanqueo(a jsonb) returns jsonb language plpgsql set search_path to 'public', 'extensions' as $$
declare c choferes := chk(a ->> 0, a ->> 1); j jornadas := jornada_activa(a ->> 0);
        v_gal numeric; v_costo numeric; v_lleno boolean; cap numeric; ppg numeric;
begin
  if j.id is null then perform e('Inicia tu jornada antes de registrar un tanqueo.'); end if;
  v_gal   := lec_num(a -> 2, 'los galones', 1000);
  v_costo := lec_num(a -> 3, 'el costo', 5000);
  if v_gal <= 0   then perform e('Los galones deben ser mayores a 0.'); end if;
  if v_costo <= 0 then perform e('El costo debe ser mayor a 0.'); end if;
  v_lleno := coalesce((a ->> 4)::boolean, true);
  select capacidad_tanque into cap from placas where id = j.placa_id or upper(trim(placa)) = upper(trim(j.placa)) order by (id = j.placa_id) desc limit 1;
  if cap is not null and v_gal > cap then perform e('Esta unidad tiene un tanque de ' || cap || ' galones. Revisa los galones.'); end if;
  ppg := v_costo / v_gal;
  if ppg < 1.5 or ppg > 6 then perform e('Revisa el costo: sale a $ ' || round(ppg, 2) || ' por galón.'); end if;
  if exists (select 1 from tanqueos where jornada_id = j.id and galones = v_gal and costo = v_costo and creado > now() - interval '2 minutes') then
    perform e('Ese tanqueo ya fue registrado.');
  end if;
  insert into tanqueos (jornada_id, chofer_id, chofer, proyecto, turno, placa_id, placa, galones, costo, lleno)
  values (j.id, c.id, trim(c.nombre), j.proyecto, j.turno, j.placa_id, j.placa, v_gal, v_costo, v_lleno);
  perform audit('tanqueo', j.placa || ' · ' || trim(c.nombre) || ' · ' || v_gal || ' gal · $ ' || v_costo || case when v_lleno then ' · lleno' else ' · parcial' end);
  return driver_state(c.id);
end $$;

-- api_core: api_jornadaFinalizar usa f_jornada_finalizar; se agregan api_tanqueo y api_lecturaRef
do $$
declare d text := pg_get_functiondef('public.api_core(text,jsonb)'::regprocedure);
        viejo text := E'if (jornada_activa(a ->> 0)).id is not null then perform f_jornada_cerrar((jornada_activa(a ->> 0)).id); end if;';
        m text := E'  when ''api_relevoAnular'' then';
begin
  if d like '%f_jornada_finalizar%' and d like '%api_tanqueo%' then return; end if;
  if (length(d) - length(replace(d, viejo, ''))) <> length(viejo) then raise exception 'bloque de api_jornadaFinalizar no encontrado o repetido'; end if;
  if (length(d) - length(replace(d, m, ''))) <> length(m) then raise exception 'marcador de api_relevoAnular no único'; end if;
  d := replace(d, viejo, 'perform f_jornada_finalizar(a);');
  d := replace(d, m, E'  when ''api_tanqueo'' then return f_tanqueo(a);\n'
    || E'  when ''api_lecturaRef'' then perform chk(a ->> 0, a ->> 1); return lec_ref(a ->> 2);\n' || m);
  execute d;
end $$;
