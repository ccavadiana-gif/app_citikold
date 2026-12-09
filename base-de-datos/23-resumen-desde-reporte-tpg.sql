-- Resumen: tipo (porteo, traslados, mov. internos) y turno (diurno, nocturno) salen de los reportes de TPG ya subidos en Conciliación.
-- Idempotente. Solo cambia f_resumen (agrega la clave 'tpg'); no toca res_semana ni api_core.
-- Turno: hm (hora del movimiento) de 07:00 a 18:59 = diurno; el resto = nocturno (misma regla que la app).
-- Semana: tpg_reporte.semana guarda el lunes; el número de semana es la semana ISO de esa fecha (30 nov 2026 = semana 49).
-- Las semanas cuyos reportes se subieron antes de guardar la hora (hm vacío) quedan con sin_hora > 0 y la app usa el turno ya guardado.

alter table tpg_reporte add column if not exists hm text not null default '';

create or replace function f_resumen() returns jsonb language sql stable as $$
  select jsonb_build_object(
    'sem', (select coalesce(jsonb_agg(to_jsonb(r) order by semana), '[]') from res_semana r),
    'prov', (select coalesce(jsonb_agg(jsonb_build_object('semana', semana, 'proveedor', proveedor, 'mov', mov) order by semana, proveedor), '[]') from res_proveedor),
    'tpg', (select coalesce(jsonb_agg(to_jsonb(q) order by q.semana), '[]') from (
        select extract(week from semana::date)::int as semana,
               count(*) filter (where serv = 'porteo')::int as porteo,
               count(*) filter (where serv = 'traslados')::int as traslados,
               count(*) filter (where serv = 'mov interno')::int as internos,
               count(*) filter (where hm >= '07:00' and hm < '19:00')::int as diurno,
               count(*) filter (where hm <> '' and not (hm >= '07:00' and hm < '19:00'))::int as nocturno,
               count(*) filter (where hm = '')::int as sin_hora
          from tpg_reporte
         where serv in ('porteo', 'traslados', 'mov interno') and semana ~ '^\d{4}-\d{2}-\d{2}$'
         group by 1) q)
  ) $$;
