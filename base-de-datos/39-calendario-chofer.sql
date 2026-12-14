-- 39 · Calendario de "Mi semana" del chofer TPG: días trabajados y días libres desde el inicio de la operación.
-- Solo lectura y aditivo: 1 función nueva + 1 caso en api_core. No crea tablas ni campos, ni toca driver_state.
-- Un día cuenta como trabajado si el chofer tiene al menos un viaje (activo o finalizado) en ese día operativo
-- 'turnos' dice en qué turno (Diurno/Nocturno) trabajó cada día. (el turno Nocturno antes de las 12:00 cuenta para el día anterior, igual que op_key). Idempotente.

create or replace function f_calendario_chofer(p_chofer text) returns jsonb language sql stable as $$
  select jsonb_build_object(
    'tpg',    coalesce((select upper(trim(proyecto)) = 'TPG' from choferes where id = p_chofer), false),
    'inicio', '2026-11-30',
    'hoy',    dia_ec(now())::text,
    'turnos', (select coalesce(jsonb_object_agg(d, ts), '{}'::jsonb)
                 from (select split_part(op_key(creado, turno), '|', 1) as d,
                              jsonb_agg(distinct turno order by turno) filter (where coalesce(turno, '') <> '') as ts
                         from viajes
                        where chofer_id = p_chofer and estado in ('activo', 'finalizado')
                          and split_part(op_key(creado, turno), '|', 1) >= '2026-11-30'
                        group by 1) y where ts is not null),
    'dias',   (select coalesce(jsonb_agg(d order by d), '[]'::jsonb)
                 from (select distinct split_part(op_key(creado, turno), '|', 1) as d
                         from viajes
                        where chofer_id = p_chofer and estado in ('activo', 'finalizado')
                          and split_part(op_key(creado, turno), '|', 1) >= '2026-11-30') x)) $$;

revoke all on function f_calendario_chofer(text) from public, anon, authenticated;

-- api_core: caso nuevo sin reescribir el resto. Requiere cédula/PIN del chofer (igual que api_driverState).
do $$
declare d text := pg_get_functiondef('public.api_core(text,jsonb)'::regprocedure); m text := E'  when ''api_login'', ''api_driverState'' then';
begin
  if d like '%api_calendarioChofer%' then return; end if;
  if (length(d) - length(replace(d, m, ''))) <> length(m) then raise exception 'marcador api_login no único'; end if;
  d := replace(d, m, E'  when ''api_calendarioChofer'' then perform chk(a ->> 0, a ->> 1); return f_calendario_chofer(a ->> 0);\n' || m);
  execute d;
end $$;

-- Rollback: 39-calendario-chofer-rollback.sql
