-- 42 · Alcance de TPG en Facturación: tercer concepto «alcance» por semana
-- Depende de 41-alcance-tpg.sql (tabla tpg_alcance): aplicar primero la 41.
-- Cambia 2 funciones existentes sin tocar tablas:
--   f_facturacion(): agrega la clave 'alcance' = [{semana (ISO), usd, viajes}] con lo reconocido por TPG en cada semana.
--   f_fac_factura_guardar(): acepta concepto 'alcance' (factura de la reliquidación); ese concepto no exige que la semana
--     esté en «facturacion», pero sí que tenga alcance reconocido. Los conceptos horas y mov quedan igual.
-- El monto del alcance sale de tpg_alcance (estado reconocido, último archivo por contenedor y día). TPG paga por hora: el USD viene del archivo.
-- Idempotente. Rollback: 42-alcance-facturacion-rollback.sql

create or replace function f_facturacion() returns jsonb language sql stable as $$
  select jsonb_build_object(
    'rows', (select coalesce(jsonb_agg(jsonb_build_object('semana', semana, 'unidades', unidades, 'dias', dias, 'horas_sin_mov', horas_sin_mov,
               'horas_con_mov', horas_con_mov, 'horas_pen', horas_pen, 'mov_real', mov_real, 'mov_exc', mov_exc, 'fact_horas', fact_horas,
               'mov_int', mov_int, 'fact_int', fact_int, 'nota', nota) order by semana), '[]') from facturacion where coalesce(unidades, 0) > 0),
    'facturas', (select coalesce(jsonb_agg(jsonb_build_object('semana', semana, 'concepto', concepto, 'numero', numero, 'fecha', fecha,
               'valor', valor, 'estado', estado, 'fecha_pago', fecha_pago, 'nota', nota)), '[]') from facturas where trim(numero) <> ''),
    'alcance', (select coalesce(jsonb_agg(jsonb_build_object('semana', q.sem, 'usd', q.usd, 'viajes', q.n) order by q.sem), '[]')
                  from (select extract(week from a.semana::date)::int as sem, round(sum(a.usd), 2) as usd, count(*) as n
                          from (select distinct on (contenedor, dia) semana, usd, estado
                                  from tpg_alcance where estado <> 'sobra' order by contenedor, dia, id desc) a
                         where a.estado = 'reconocido' group by 1) q),
    'param', cfg('facParam'), 'now', ms(now())) $$;

create or replace function f_fac_factura_guardar(o jsonb) returns jsonb language plpgsql set search_path to 'public', 'extensions' as $$
declare s int := fac_num(o -> 'semana', 'La semana', 1, 99, true); num text := trim(coalesce(o ->> 'numero', '')); fp text;
begin
  if coalesce(o ->> 'concepto', '') not in ('horas','mov','alcance') then perform e('Reporte no válido.'); end if;
  if num = '' then perform e('Falta el número de factura.'); end if;
  if length(num) > 40 then perform e('El número de factura es demasiado largo.'); end if;
  if coalesce(o ->> 'estado', '') not in ('Emitida','Cobrada') then perform e('Estado no válido.'); end if;
  fp := fac_fecha(o ->> 'fecha_pago', 'La fecha de cobro', true);
  if o ->> 'estado' = 'Cobrada' and fp = '' then perform e('Indica la fecha de cobro.'); end if;
  if o ->> 'estado' <> 'Cobrada' then fp := ''; end if;
  if o ->> 'concepto' = 'alcance' then
    if not exists (select 1 from tpg_alcance where estado = 'reconocido' and extract(week from semana::date)::int = s) then
      perform e('La semana ' || s || ' no tiene alcance reconocido cargado en Conciliación.');
    end if;
  elsif not exists (select 1 from facturacion where semana = s) then perform e('Primero ingresa la semana ' || s || '.'); end if;
  insert into facturas values (s, o ->> 'concepto', num, fac_fecha(o ->> 'fecha', 'La fecha de la factura', false),
    fac_num(o -> 'valor', 'El valor de la factura', 0, 10000000, false), o ->> 'estado', fp, left(coalesce(o ->> 'nota', ''), 200))
  on conflict (semana, concepto) do update set numero = excluded.numero, fecha = excluded.fecha, valor = excluded.valor,
    estado = excluded.estado, fecha_pago = excluded.fecha_pago, nota = excluded.nota;
  perform audit('fac_factura', 'semana ' || s || ' ' || (o ->> 'concepto') || ' · ' || num);
  return 'true';
end $$;
