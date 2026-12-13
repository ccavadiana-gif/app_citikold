-- Deshace la 29: quita los 2 casos de api_core y las 2 funciones. Los usuarios creados quedan en la tabla accesos.
do $$
declare d text := pg_get_functiondef('public.api_core(text,jsonb)'::regprocedure);
  l1 text := E'  when ''api_usuarios'' then perform auth(a ->> 0); return f_usuarios_listar();\n';
  l2 text := E'  when ''api_usuarioGuardar'' then perform auth(a ->> 0); return f_usuario_guardar(coalesce(a -> 1, ''{}''));\n';
begin
  if d not like '%api_usuarioGuardar%' then return; end if;
  execute replace(replace(d, l1, ''), l2, '');
end $$;
drop function if exists f_usuario_guardar(jsonb);
drop function if exists f_usuarios_listar();
