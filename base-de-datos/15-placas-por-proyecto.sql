-- Placas por proyecto (Recursos › Placas)
-- 1. Despacho y administrador reciben TODAS las placas, también las de proyectos que hoy no están activos
--    (FULL y VACIO). Antes solo llegaban las de TPG, por eso en Recursos se veían 19 de 99.
--    El proyecto es la "casa" de la placa: puede trabajar en cualquier proyecto; al asignar salen primero las del proyecto.
-- 2. Nueva acción api_placasLote (solo administrador): pasar varias placas a un proyecto y/o activarlas de una vez.
-- 3. Activa las 4 placas de TPG que estaban inactivas (GBP3036, GBP3038, GBP5902, GBO8121), como en la hoja Placas.
-- 4. Activa FULL y VACIO como proyectos (como en la hoja Placas): aparecen al asignar viajes, cada uno con sus placas.
-- 5. GBO7860, GBO7862, GBO7866 y GBO7867 pasan a FULL (como en la hoja); siguen trabajando en TPG sin problema.
-- No toca viajes, choferes, facturación, conciliación ni el puente. Se puede ejecutar más de una vez.

-- 1 ------------------------------------------------------------------
create or replace function f_admin_state(n int) returns jsonb language sql stable as $$
  with nn as (select greatest(400, coalesce(n, 0)) as nn, coalesce(nullif(n, 0), 300) as nv),
  pv as (select upper(x) p from unnest(cfg_list('proyectos')) x),
  vv as (select * from (select * from v_viajes order by creado desc limit (select nv from nn)) z)
  select jsonb_build_object(
    'placas', (select coalesce(jsonb_agg(jsonb_build_object('id', id, 'placa', trim(placa), 'tipo', tipo, 'proyecto', proyecto, 'habilitada', habilitada)), '[]')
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

-- 2 ------------------------------------------------------------------
-- ids: lista de id de placas. c: {"proyecto": "TPG"} y/o {"habilitada": true}
create or replace function f_placas_lote(ids jsonb, c jsonb) returns jsonb language plpgsql as $$
declare n int;
begin
  if jsonb_typeof(ids) <> 'array' or jsonb_array_length(ids) = 0 then perform e('No elegiste placas.'); end if;
  if not (c ? 'proyecto' or c ? 'habilitada') then perform e('No hay cambios.'); end if;
  if c ? 'proyecto' and coalesce(c ->> 'proyecto', '') <> '' and not ((c ->> 'proyecto') = any (cfg_list('proyectosTodos'))) then
    perform e('Proyecto no válido.'); end if;
  update placas set proyecto = case when c ? 'proyecto' then coalesce(c ->> 'proyecto', '') else proyecto end,
                    habilitada = case when c ? 'habilitada' then (c ->> 'habilitada')::boolean else habilitada end
   where id in (select jsonb_array_elements_text(ids));
  get diagnostics n = row_count;
  perform audit('catalogo_lote', 'placas: ' || n || ' · ' || c::text);
  return to_jsonb(n);
end $$;
revoke all on function f_placas_lote(jsonb, jsonb) from public, anon, authenticated;

-- api_core: se agrega el caso sin reescribir el resto de la función.
do $$
declare d text := pg_get_functiondef('public.api_core(text,jsonb)'::regprocedure); m1 text := E'  when ''api_saveItem'' then';
begin
  if d like '%api_placasLote%' then return; end if;
  if (length(d) - length(replace(d, m1, ''))) <> length(m1) then raise exception 'marcador no único en api_core'; end if;
  d := replace(d, m1, E'  when ''api_placasLote'' then perform auth(a ->> 0); return f_placas_lote(coalesce(a -> 1, ''[]''), coalesce(a -> 2, ''{}''));\n' || m1);
  execute d;
end $$;

-- 3 ------------------------------------------------------------------
update placas set habilitada = true where placa in ('GBP3036', 'GBP3038', 'GBP5902', 'GBO8121');

-- 4 ------------------------------------------------------------------
update config set datos = jsonb_set(datos, '{proyectos}', '["TPG", "FULL", "VACIO"]'::jsonb) where id = 1;

-- 5 ------------------------------------------------------------------
update placas set proyecto = 'FULL' where placa in ('GBO7860', 'GBO7862', 'GBO7866', 'GBO7867');

-- Revisión: debe quedar TPG 15, FULL 67 y VACIO 17, todas activas
select proyecto, count(*) filter (where habilitada) as activas, count(*) filter (where not habilitada) as inactivas
from placas group by proyecto order by proyecto;
