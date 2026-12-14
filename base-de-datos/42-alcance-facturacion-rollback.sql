-- Rollback de 42-alcance-facturacion.sql: deja f_facturacion() y f_fac_factura_guardar() como estaban.
-- Las facturas de concepto 'alcance' ya guardadas se borran (no las entiende la versión anterior).
delete from facturas where concepto = 'alcance';
create or replace function f_facturacion() returns jsonb language sql stable as $$
  select jsonb_build_object(
    'rows', (select coalesce(jsonb_agg(jsonb_build_object('semana', semana, 'unidades', unidades, 'dias', dias, 'horas_sin_mov', horas_sin_mov,
               'horas_con_mov', horas_con_mov, 'horas_pen', horas_pen, 'mov_real', mov_real, 'mov_exc', mov_exc, 'fact_horas', fact_horas,
               'mov_int', mov_int, 'fact_int', fact_int, 'nota', nota) order by semana), '[]') from facturacion where coalesce(unidades, 0) > 0),
    'facturas', (select coalesce(jsonb_agg(jsonb_build_object('semana', semana, 'concepto', concepto, 'numero', numero, 'fecha', fecha,
               'valor', valor, 'estado', estado, 'fecha_pago', fecha_pago, 'nota', nota)), '[]') from facturas where trim(numero) <> ''),
    'param', cfg('facParam'), 'now', ms(now())) $$;

create or replace function f_fac_factura_guardar(o jsonb) returns jsonb language plpgsql set search_path to 'public', 'extensions' as $$
declare s int := fac_num(o -> 'semana', 'La semana', 1, 99, true); num text := trim(coalesce(o ->> 'numero', '')); fp text;
begin
  if coalesce(o ->> 'concepto', '') not in ('horas','mov') then perform e('Reporte no válido.'); end if;
  if num = '' then perform e('Falta el número de factura.'); end if;
  if length(num) > 40 then perform e('El número de factura es demasiado largo.'); end if;
  if coalesce(o ->> 'estado', '') not in ('Emitida','Cobrada') then perform e('Estado no válido.'); end if;
  fp := fac_fecha(o ->> 'fecha_pago', 'La fecha de cobro', true);
  if o ->> 'estado' = 'Cobrada' and fp = '' then perform e('Indica la fecha de cobro.'); end if;
  if o ->> 'estado' <> 'Cobrada' then fp := ''; end if;
  if not exists (select 1 from facturacion where semana = s) then perform e('Primero ingresa la semana ' || s || '.'); end if;
  insert into facturas values (s, o ->> 'concepto', num, fac_fecha(o ->> 'fecha', 'La fecha de la factura', false),
    fac_num(o -> 'valor', 'El valor de la factura', 0, 10000000, false), o ->> 'estado', fp, left(coalesce(o ->> 'nota', ''), 200))
  on conflict (semana, concepto) do update set numero = excluded.numero, fecha = excluded.fecha, valor = excluded.valor,
    estado = excluded.estado, fecha_pago = excluded.fecha_pago, nota = excluded.nota;
  perform audit('fac_factura', 'semana ' || s || ' ' || (o ->> 'concepto') || ' · ' || num);
  return 'true';
end $$;
