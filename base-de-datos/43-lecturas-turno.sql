-- 43 · Lecturas por turno (sección «Lecturas» del administrador)
-- Muestra lo que el chofer escribe en cada turno: km y horómetro de inicio y de cierre, tanque lleno y tanqueos.
--   f_lecturas_turno(a)    solo lectura: admin, despacho (los 2 asistentes) y jefatura (solo consulta). Últimos 60 días.
--   f_lectura_corregir(a)  administrador y despacho (los 2 asistentes); Jefatura nunca. Cambia una o más lecturas de una jornada y deja el valor anterior y el nuevo en auditoría.
-- Aditivo: 3 funciones nuevas + 2 casos en api_core. No crea tablas ni campos. Idempotente.
-- Por tocar api_core, aplicar en domingo. Rollback: 43-lecturas-turno-rollback.sql

-- Un valor escrito por el administrador al corregir: vacío = no cambiar; "-" = borrar la lectura; si no, un número (coma o punto).
create or replace function lec_corr(v jsonb, nombre text, mx numeric) returns text language plpgsql immutable set search_path to 'public', 'extensions' as $$
declare t text := replace(trim(coalesce(v #>> '{}', '')), ',', '.');
begin
  if t = '' then return 'keep'; end if;
  if t = '-' then return 'null'; end if;
  if t !~ '^[0-9]{1,9}(\.[0-9]{1,2})?$' then perform e('Escribe solo números en ' || nombre || ' (usa "-" para borrar la lectura).'); end if;
  if t::numeric > mx then perform e('El valor de ' || nombre || ' es demasiado alto (máximo ' || mx || ').'); end if;
  return t;
end $$;

create or replace function f_lecturas_turno(a jsonb) returns jsonb language plpgsql set search_path to 'public', 'extensions' as $$
declare u accesos := acceso(a ->> 0); rows jsonb; desde timestamptz;
begin
  if u.rol not in ('admin', 'despacho', 'jefatura') then perform e('Tu usuario no tiene permiso para esta pantalla.'); end if;
  -- solo desde que existen lecturas (antes los choferes no las anotaban), con tope de 60 días
  select greatest(coalesce(min(inicio), now()), now() - interval '60 days') into desde from jornadas where km_ini is not null or hor_ini is not null;
  -- fila: [id, día operativo, turno, placa, chofer, inicio ms, fin ms, estado, km ini, km fin, hor ini, hor fin, tanque lleno,
  --        n tanqueos, galones, km de cierre anterior de la unidad, horómetro de cierre anterior de la unidad]
  select coalesce(jsonb_agg(jsonb_build_array(x.id, split_part(op_key(x.inicio, x.turno), '|', 1), x.turno, x.placa, x.chofer, ms(x.inicio), ms(x.fin), x.estado,
           x.km_ini, x.km_fin, x.hor_ini, x.hor_fin, x.tanque_lleno, coalesce(t.n, 0), coalesce(t.gal, 0), x.pkm, x.phor) order by x.inicio desc), '[]'::jsonb) into rows
    from (select j.id, j.inicio, j.fin, j.turno, j.placa, trim(j.chofer) as chofer, j.estado,
                 j.km_ini::numeric as km_ini, j.km_fin::numeric as km_fin, j.hor_ini::numeric as hor_ini, j.hor_fin::numeric as hor_fin, j.tanque_lleno,
                 lag(j.km_fin::numeric) over (partition by j.placa order by j.inicio) as pkm,
                 lag(j.hor_fin::numeric) over (partition by j.placa order by j.inicio) as phor
            from jornadas j where j.inicio >= desde - interval '2 days') x
    left join (select jornada_id, count(*) as n, sum(galones) as gal from tanqueos group by 1) t on t.jornada_id = x.id
   where x.inicio >= desde;
  return jsonb_build_object('rows', rows, 'hoy', dia_ec(now())::text, 'rol', u.rol);
end $$;
revoke all on function f_lecturas_turno(jsonb) from public, anon, authenticated;

-- a = [pin, id de jornada, km inicio, horómetro inicio, km cierre, horómetro cierre]
create or replace function f_lectura_corregir(a jsonb) returns jsonb language plpgsql set search_path to 'public', 'extensions' as $$
declare u accesos := acceso(a ->> 0); j jornadas; c1 text; c2 text; c3 text; c4 text;
        nki numeric; nhi numeric; nkf numeric; nhf numeric; cambios text := '';
begin
  if u.rol not in ('admin', 'despacho') then perform e('Solo el administrador y despacho pueden corregir una lectura.'); end if;
  select * into j from jornadas where id = a ->> 1 for update;
  if j.id is null then perform e('No se encontró la jornada.'); end if;
  c1 := lec_corr(a -> 2, 'el km de inicio', 3000000);
  c2 := lec_corr(a -> 3, 'el horómetro de inicio', 300000);
  c3 := lec_corr(a -> 4, 'el km de cierre', 3000000);
  c4 := lec_corr(a -> 5, 'el horómetro de cierre', 300000);
  if c1 = 'keep' and c2 = 'keep' and c3 = 'keep' and c4 = 'keep' then perform e('No escribiste ninguna lectura nueva.'); end if;
  nki := case c1 when 'keep' then j.km_ini::numeric  when 'null' then null else c1::numeric end;
  nhi := case c2 when 'keep' then j.hor_ini::numeric when 'null' then null else c2::numeric end;
  nkf := case c3 when 'keep' then j.km_fin::numeric  when 'null' then null else c3::numeric end;
  nhf := case c4 when 'keep' then j.hor_fin::numeric when 'null' then null else c4::numeric end;
  if nki is not null and nkf is not null and nkf < nki then perform e('El km de cierre no puede ser menor al de inicio.'); end if;
  if nhi is not null and nhf is not null and nhf < nhi then perform e('El horómetro de cierre no puede ser menor al de inicio.'); end if;
  if c1 <> 'keep' then cambios := cambios || ' · km inicio ' || coalesce(j.km_ini::text, 'vacío') || ' → ' || coalesce(nki::text, 'vacío'); end if;
  if c2 <> 'keep' then cambios := cambios || ' · horómetro inicio ' || coalesce(j.hor_ini::text, 'vacío') || ' → ' || coalesce(nhi::text, 'vacío'); end if;
  if c3 <> 'keep' then cambios := cambios || ' · km cierre ' || coalesce(j.km_fin::text, 'vacío') || ' → ' || coalesce(nkf::text, 'vacío'); end if;
  if c4 <> 'keep' then cambios := cambios || ' · horómetro cierre ' || coalesce(j.hor_fin::text, 'vacío') || ' → ' || coalesce(nhf::text, 'vacío'); end if;
  update jornadas set km_ini = nki, hor_ini = nhi, km_fin = nkf, hor_fin = nhf where id = j.id;
  perform audit('correccion_lectura', trim(j.placa) || ' · ' || trim(j.chofer) || ' · ' || j.turno || cambios || ' (desde la sección Lecturas)');
  return jsonb_build_object('ok', true);
end $$;
revoke all on function f_lectura_corregir(jsonb) from public, anon, authenticated;

-- api_core: dos casos nuevos. La consulta entra en la lista de solo lectura (junto a api_diasChofer); la corrección no (queda con bloqueo).
do $$
declare d text := pg_get_functiondef('public.api_core(text,jsonb)'::regprocedure);
        lista text := E'\'api_diasChofer\',';
        m text := E'  when \'api_login\', \'api_driverState\' then';
begin
  if d like '%api_lecturasTurno%' then return; end if;
  if (length(d) - length(replace(d, lista, ''))) <> length(lista) then raise exception 'api_diasChofer no está en la lista de solo lectura o se repite (aplicar antes la 40)'; end if;
  if (length(d) - length(replace(d, m, ''))) <> length(m) then raise exception 'marcador api_login no único'; end if;
  d := replace(d, lista, E'\'api_diasChofer\',\'api_lecturasTurno\',');
  d := replace(d, m, E'  when \'api_lecturasTurno\' then return f_lecturas_turno(a);\n  when \'api_lecturaCorregir\' then return f_lectura_corregir(a);\n' || m);
  execute d;
end $$;

-- Rollback: 43-lecturas-turno-rollback.sql
