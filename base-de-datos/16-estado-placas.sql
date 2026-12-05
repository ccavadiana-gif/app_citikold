-- Estado de cada placa: Operativa, En taller o Fuera de servicio (con nota y desde cuándo).
-- Requiere haber ejecutado antes 15-placas-por-proyecto.sql.
-- - Solo las placas Operativas se pueden asignar a viajes (la placa queda "habilitada" solo si está Operativa).
--   Al poner una placa En taller, el siguiente viaje automático de esa placa ya no se crea.
-- - Cada cambio de estado queda en el historial placas_estado_hist (para saber cuántos días estuvo en taller).
-- - No toca el plan de mantenimiento (tabla mantenimiento: tareas cada X km); son cosas distintas.
-- Se puede ejecutar más de una vez.

alter table placas add column if not exists estado text not null default 'Operativa';
alter table placas add column if not exists estado_nota text not null default '';
alter table placas add column if not exists estado_desde timestamptz;
do $$ begin
  alter table placas add constraint placas_estado_ok check (estado in ('Operativa', 'En taller', 'Fuera de servicio'));
exception when duplicate_object then null; end $$;

create table if not exists placas_estado_hist (
  id       text primary key default nuevo_id(),
  placa_id text not null,
  placa    text not null,
  estado   text not null,
  nota     text not null default '',
  desde    timestamptz not null default now(),
  por      text not null default ''
);
alter table placas_estado_hist enable row level security;
revoke all on placas_estado_hist from anon, authenticated;

-- Mantiene estado y habilitada de acuerdo: Operativa = habilitada; En taller / Fuera de servicio = no habilitada.
create or replace function placas_estado_sync() returns trigger language plpgsql as $$
begin
  new.estado := coalesce(new.estado, 'Operativa'); new.estado_nota := coalesce(new.estado_nota, '');
  new.habilitada := coalesce(new.habilitada, true);
  if tg_op = 'INSERT' then
    if new.estado = 'Operativa' and not new.habilitada then new.estado := 'Fuera de servicio'; end if;
    new.habilitada := new.estado = 'Operativa';
    new.estado_desde := coalesce(new.estado_desde, now());
  else
    if new.estado is distinct from old.estado then
      new.habilitada := new.estado = 'Operativa';
    elsif new.habilitada is distinct from old.habilitada then
      new.estado := case when new.habilitada then 'Operativa' else 'Fuera de servicio' end;
    end if;
    if new.estado is distinct from old.estado then
      new.estado_desde := now();
      if new.estado = 'Operativa' then new.estado_nota := ''; end if;
    end if;
  end if;
  if tg_op = 'INSERT' or new.estado is distinct from old.estado or new.estado_nota is distinct from old.estado_nota then
    insert into placas_estado_hist (placa_id, placa, estado, nota, por)
    values (new.id, trim(new.placa), new.estado, new.estado_nota, coalesce(nullif(current_setting('app.actor', true), ''), ''));
  end if;
  return new;
end $$;
drop trigger if exists placas_estado_sync on placas;
create trigger placas_estado_sync before insert or update on placas for each row execute function placas_estado_sync();

-- Estado inicial: las placas inactivas quedan Fuera de servicio, las demás Operativas.
update placas set estado = case when habilitada then 'Operativa' else 'Fuera de servicio' end,
                  estado_desde = coalesce(estado_desde, now())
 where estado_desde is null;

-- Despacho y administrador reciben el estado de cada placa
create or replace function f_admin_state(n int) returns jsonb language sql stable as $$
  with nn as (select greatest(400, coalesce(n, 0)) as nn, coalesce(nullif(n, 0), 300) as nv),
  pv as (select upper(x) p from unnest(cfg_list('proyectos')) x),
  vv as (select * from (select * from v_viajes order by creado desc limit (select nv from nn)) z)
  select jsonb_build_object(
    'placas', (select coalesce(jsonb_agg(jsonb_build_object('id', id, 'placa', trim(placa), 'tipo', tipo, 'proyecto', proyecto, 'habilitada', habilitada,
                 'estado', estado, 'estado_nota', estado_nota, 'estado_desde', ms(estado_desde))), '[]')
                 from placas),
    'choferes', (select coalesce(jsonb_agg(jsonb_build_object('id', id, 'nombre', trim(nombre), 'telefono', telefono, 'proyecto', proyecto,
                   'habilitada', habilitada, 'pin', pin)), '[]')
                 from choferes where proyecto = '' or upper(proyecto) in (select p from pv)),
    'viajes', (select coalesce(jsonb_agg(j_trip(vv) || jsonb_build_object('ciclo', coalesce(to_jsonb(ciclo(vv.id, vv.placa, vv.t1, vv.estado)), '""'::jsonb)) order by vv.creado), '[]') from vv),
    'relevos', (select coalesce(jsonb_agg(j_rel(r) order by r.creado), '[]') from (select * from relevos order by creado desc limit 400) r),
    'prog', (select coalesce(jsonb_agg(j_prog(x) order by x.creado), '[]') from (select * from programacion order by creado desc limit 400) x),
    'jornadas', (select coalesce(jsonb_agg(j_jor(x) order by x.creado), '[]') from (select * from jornadas order by creado desc limit (select nn from nn)) x),
    'paradas', (select coalesce(jsonb_agg(j_par(x) order by x.creado), '[]') from (select * from paradas order by creado desc limit (select nn from nn)) x),
    'now', ms(now())) $$;

-- Cambiar el estado de una o varias placas. ids: lista de id. Lo usa el administrador en Recursos › Placas.
create or replace function f_placa_estado(ids jsonb, p_estado text, p_nota text) returns jsonb language plpgsql as $$
declare n int;
begin
  if jsonb_typeof(ids) <> 'array' or jsonb_array_length(ids) = 0 then perform e('No elegiste placas.'); end if;
  if coalesce(p_estado, '') not in ('Operativa', 'En taller', 'Fuera de servicio') then perform e('Elige el estado: Operativa, En taller o Fuera de servicio.'); end if;
  update placas set estado = p_estado, estado_nota = case when p_estado = 'Operativa' then '' else left(trim(coalesce(p_nota, '')), 200) end
   where id in (select jsonb_array_elements_text(ids));
  get diagnostics n = row_count;
  perform audit('placa_estado', n || ' placa(s) → ' || p_estado || coalesce(' · ' || nullif(trim(p_nota), ''), ''));
  return to_jsonb(n);
end $$;
revoke all on function f_placa_estado(jsonb, text, text) from public, anon, authenticated;

do $$
declare d text := pg_get_functiondef('public.api_core(text,jsonb)'::regprocedure); m1 text := E'  when ''api_saveItem'' then';
begin
  if d like '%api_placaEstado%' then return; end if;
  if (length(d) - length(replace(d, m1, ''))) <> length(m1) then raise exception 'marcador no único en api_core'; end if;
  d := replace(d, m1, E'  when ''api_placaEstado'' then perform auth(a ->> 0); return f_placa_estado(coalesce(a -> 1, ''[]''), a ->> 2, a ->> 3);\n' || m1);
  execute d;
end $$;

-- Revisión: placas por proyecto y estado
select proyecto, estado, count(*) from placas group by 1, 2 order by 1, 2;
