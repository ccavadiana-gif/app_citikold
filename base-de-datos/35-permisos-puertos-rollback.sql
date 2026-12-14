-- Deshace 35-permisos-puertos.sql. Los permisos de puerto ya cargados se conservan como documentos del tipo
-- "Permiso de puerto <PUERTO>" (sin puerto separado). Después de ejecutar este archivo, ejecuta de nuevo
-- 33-documentos.sql y luego 34-documentos-archivo.sql: son repetibles y devuelven las funciones a su versión anterior.
do $$
declare d text := pg_get_functiondef('public.api_core(text,jsonb)'::regprocedure); r text;
begin
  foreach r in array array[
    E'  when ''api_documentoPuertoNuevo'' then perform auth(a ->> 0); return f_documento_puerto_nuevo(a ->> 1);\n',
    E'  when ''api_documentoPuertoBorrar'' then perform auth(a ->> 0); return f_documento_puerto_borrar(a ->> 1);\n'] loop
    d := replace(d, r, '');
  end loop;
  execute d;
end $$;
drop index if exists documentos_uno;
update documentos set tipo = tipo || ' ' || puerto where puerto <> '';
alter table documentos drop column if exists puerto;
create unique index if not exists documentos_uno on documentos (ent, ent_id, lower(tipo));
drop function if exists f_documento_puerto_borrar(text);
drop function if exists f_documento_puerto_nuevo(text);
drop table if exists documentos_puertos;
