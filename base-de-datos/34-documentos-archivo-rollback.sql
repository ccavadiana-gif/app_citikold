-- Deshace 34-documentos-archivo.sql: quita las funciones y la tabla de archivos (se pierden los PDF subidos).
-- Los documentos de 33-documentos.sql se conservan.
do $$
declare d text := pg_get_functiondef('public.api_core(text,jsonb)'::regprocedure); r text;
begin
  foreach r in array array[
    E'  when ''api_documentoArchivoGuardar'' then perform auth(a ->> 0); return f_documento_archivo_guardar(a ->> 1, a ->> 2, a ->> 3);\n',
    E'  when ''api_documentoArchivo'' then perform auth(a ->> 0, ''documentos''); return f_documento_archivo_leer(a ->> 1);\n',
    E'  when ''api_documentoArchivoBorrar'' then perform auth(a ->> 0); return f_documento_archivo_borrar(a ->> 1);\n'] loop
    d := replace(d, r, '');
  end loop;
  execute d;
end $$;

create or replace function f_documentos_listar() returns jsonb language sql stable as $$
  select jsonb_build_object(
    'hoy', to_char((now() at time zone 'America/Guayaquil')::date, 'YYYY-MM-DD'),
    'tipos', jsonb_build_object('placa', to_jsonb(f_documentos_tipos('placa')), 'chofer', to_jsonb(f_documentos_tipos('chofer'))),
    'docs', coalesce((
      select jsonb_agg(jsonb_build_object(
          'id', d.id, 'ent', d.ent, 'ent_id', d.ent_id, 'nombre', x.nombre, 'proyecto', x.proyecto, 'activo', x.activo,
          'tipo', d.tipo, 'numero', d.numero, 'emision', to_char(d.emision, 'YYYY-MM-DD'), 'vence', to_char(d.vence, 'YYYY-MM-DD'),
          'enlace', d.enlace, 'nota', d.nota) order by d.vence, x.nombre)
      from documentos d
      join (select 'placa' as ent, id, trim(placa) as nombre, proyecto, habilitada as activo from placas
            union all
            select 'chofer', id, trim(nombre), proyecto, habilitada from choferes) x on x.ent = d.ent and x.id = d.ent_id), '[]'::jsonb),
    'placas', coalesce((select jsonb_agg(jsonb_build_object('id', id, 'nombre', trim(placa), 'proyecto', proyecto, 'activo', habilitada) order by trim(placa)) from placas), '[]'::jsonb),
    'choferes', coalesce((select jsonb_agg(jsonb_build_object('id', id, 'nombre', trim(nombre), 'proyecto', proyecto, 'activo', habilitada) order by trim(nombre)) from choferes), '[]'::jsonb))
$$;
revoke all on function f_documentos_listar() from public, anon, authenticated;

drop function if exists f_documento_archivo_borrar(text);
drop function if exists f_documento_archivo_leer(text);
drop function if exists f_documento_archivo_guardar(text, text, text);
drop table if exists documentos_archivos;
