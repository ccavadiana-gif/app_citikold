-- Deshace 33-documentos.sql: quita las funciones y la tabla de documentos (se pierden los documentos cargados).
-- Las funciones api_documentos* dejan de existir en api_core; el permiso 'documentos' de despacho queda sin efecto.
do $$
declare d text := pg_get_functiondef('public.api_core(text,jsonb)'::regprocedure); r text;
begin
  foreach r in array array[
    E'  when ''api_documentos'' then perform auth(a ->> 0, ''documentos''); return f_documentos_listar();\n',
    E'  when ''api_documentoGuardar'' then perform auth(a ->> 0); return f_documento_guardar(coalesce(a -> 1, ''{}''));\n',
    E'  when ''api_documentoBorrar'' then perform auth(a ->> 0); return f_documento_borrar(a ->> 1);\n'] loop
    d := replace(d, r, '');
  end loop;
  execute d;
end $$;
do $$
declare d text := pg_get_functiondef('public.auth(text,text)'::regprocedure);
begin
  if d like E'%''recursos'',''documentos''%' then execute replace(d, E'''recursos'',''documentos'']', E'''recursos'']'); end if;
end $$;
drop function if exists f_documento_borrar(text);
drop function if exists f_documento_guardar(jsonb);
drop function if exists f_documentos_listar();
drop function if exists f_documentos_tipos(text);
drop table if exists documentos;
