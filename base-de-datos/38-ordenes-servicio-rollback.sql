-- Rollback de 38-ordenes-servicio.sql: quita órdenes de servicio, órdenes de compra (con sus PDF) y sus funciones.
-- Los viajes, clientes y tarifas no se tocan. Si vas a deshacer también el 36, corre ESTE rollback primero.
do $$
declare d text := pg_get_functiondef('public.api_core(text,jsonb)'::regprocedure); l text;
begin
  foreach l in array array['api_ordenes','api_ordenGuardar','api_ordenEliminar','api_ocGuardar','api_ocEliminar','api_ocArchivoGuardar','api_ocArchivo','api_ocArchivoBorrar'] loop
    d := regexp_replace(d, E'  when ''' || l || E''' then[^\n]*\n', '', 'g');
  end loop;
  execute d;
end $$;
drop function if exists f_oc_archivo_borrar(bigint);
drop function if exists f_oc_archivo_leer(bigint);
drop function if exists f_oc_archivo_guardar(bigint, text, text);
drop function if exists f_oc_eliminar(jsonb);
drop function if exists f_oc_guardar(jsonb);
drop function if exists f_orden_eliminar(jsonb);
drop function if exists f_orden_guardar(jsonb);
drop function if exists f_ordenes_listar();
drop function if exists f_orden_avance(text, date, date, text, text);
drop table if exists ordenes_servicio;
drop table if exists ordenes_compra_archivos;
drop table if exists ordenes_compra;
