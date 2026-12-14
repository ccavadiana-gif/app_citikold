-- Rollback de 39-facturacion-clientes.sql: quita las prefacturas guardadas (con sus líneas) y sus funciones.
-- Los viajes, clientes, tarifas y órdenes no se tocan. Si vas a deshacer también el 38 o el 36, corre ESTE rollback primero.
do $$
declare d text := pg_get_functiondef('public.api_core(text,jsonb)'::regprocedure); l text;
begin
  foreach l in array array['api_prefacturas','api_prefacturaCalcular','api_prefacturaEmitir','api_prefacturaDetalle','api_prefacturaEstado'] loop
    d := regexp_replace(d, E'  when ''' || l || E''' then[^\n]*\n', '', 'g');
  end loop;
  execute d;
end $$;
drop function if exists f_prefactura_estado(jsonb);
drop function if exists f_prefactura_emitir(jsonb);
drop function if exists f_prefactura_detalle(bigint);
drop function if exists f_prefacturas_listar();
drop function if exists f_fact_calcular(bigint, date, date);
drop table if exists prefactura_lineas;
drop table if exists prefacturas;
