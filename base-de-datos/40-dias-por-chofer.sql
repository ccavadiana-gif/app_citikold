-- 40 · Días trabajados por chofer y turno (sección «Días por chofer» del administrador)
-- Solo lectura y aditivo: 1 función nueva + 1 caso en api_core. No crea tablas ni campos.
-- Un día cuenta como trabajado si el chofer tiene al menos un viaje (activo o finalizado) en ese día operativo;
-- el turno es el del viaje (lo asigna despacho). El Nocturno antes de las 12:00 cuenta para el día anterior (op_key).
-- Un día con viajes en los dos turnos aparece en las dos filas (una por día + turno).
-- Permiso: admin, despacho (los 2 asistentes) y jefatura (solo consulta). Idempotente. Por tocar api_core, aplicar en domingo.
-- Rollback: 40-dias-por-chofer-rollback.sql

create or replace function f_dias_chofer(a jsonb) returns jsonb language plpgsql set search_path to 'public', 'extensions' as $$
declare u accesos := acceso(a ->> 0); rows jsonb; chof jsonb;
begin
  if u.rol not in ('admin', 'despacho', 'jefatura') then perform e('Tu usuario no tiene permiso para esta pantalla.'); end if;
  -- filas: [chofer_id, día operativo, turno, viajes]; últimos 180 días
  select coalesce(jsonb_agg(jsonb_build_array(x.chofer_id, x.dia, x.turno, x.n) order by x.dia, x.chofer_id, x.turno), '[]'::jsonb) into rows
    from (select v.chofer_id, split_part(op_key(v.creado, v.turno), '|', 1) as dia, v.turno, count(*) as n
            from viajes v
           where v.chofer_id <> '' and v.estado in ('activo', 'finalizado') and v.turno in ('Diurno', 'Nocturno')
             and v.creado > now() - interval '180 days'
           group by 1, 2, 3) x;
  -- choferes: [id, nombre, proyecto, situación]; también los que no tienen días, para que se vea que descansaron
  select coalesce(jsonb_agg(jsonb_build_array(c.id, trim(c.nombre), c.proyecto, coalesce(c.situacion, '')) order by lower(trim(c.nombre))), '[]'::jsonb) into chof
    from choferes c;
  return jsonb_build_object('rows', rows, 'chof', chof, 'hoy', dia_ec(now())::text, 'rol', u.rol);
end $$;

revoke all on function f_dias_chofer(jsonb) from public, anon, authenticated;

-- api_core: caso nuevo (sin bloqueo en fila, como las demás consultas de solo lectura) sin reescribir el resto
do $$
declare d text := pg_get_functiondef('public.api_core(text,jsonb)'::regprocedure);
        lista text := E'''api_conciliacionViajes'',''api_logError''';
        m text := E'  when ''api_login'', ''api_driverState'' then';
begin
  if d like '%api_diasChofer%' then return; end if;
  if (length(d) - length(replace(d, lista, ''))) <> length(lista) then raise exception 'lista de funciones de solo lectura no encontrada o repetida'; end if;
  if (length(d) - length(replace(d, m, ''))) <> length(m) then raise exception 'marcador api_login no único'; end if;
  d := replace(d, lista, E'''api_conciliacionViajes'',''api_diasChofer'',''api_logError''');
  d := replace(d, m, E'  when ''api_diasChofer'' then return f_dias_chofer(a);\n' || m);
  execute d;
end $$;

-- Rollback: 40-dias-por-chofer-rollback.sql
