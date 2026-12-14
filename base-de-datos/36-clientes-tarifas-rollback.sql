-- Rollback de 36-clientes-tarifas.sql: quita clientes, tarifas y sus funciones. Los viajes no se tocan.
-- config.clientes queda como estaba (la lista de clientes activos); si desactivaste alguno, vuelve a escribirlo en config.
do $$
declare d text := pg_get_functiondef('public.api_core(text,jsonb)'::regprocedure); l text;
begin
  foreach l in array array['api_clientes','api_clienteGuardar','api_tarifaGuardar','api_tarifaEliminar'] loop
    d := regexp_replace(d, E'  when ''' || l || E''' then[^\n]*\n', '', 'g');
  end loop;
  execute d;
end $$;
drop function if exists f_tarifa_vigente(text, text, date);
drop function if exists f_tarifa_eliminar(jsonb);
drop function if exists f_tarifa_guardar(jsonb);
drop function if exists f_cliente_guardar(jsonb);
drop function if exists f_clientes_listar();
drop function if exists f_clientes_sync();
drop table if exists tarifas;
drop table if exists clientes;
