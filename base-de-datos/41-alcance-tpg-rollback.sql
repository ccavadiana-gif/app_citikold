-- Rollback de 41-alcance-tpg.sql: quita los casos de api_core, las funciones y la tabla (se pierden los alcances cargados).
do $$
declare d text := pg_get_functiondef('public.api_core(text,jsonb)'::regprocedure);
begin
  d := replace(d, E'''api_diasChofer'',''api_alcance'',''api_logError''', E'''api_diasChofer'',''api_logError''');
  d := replace(d, E'  when ''api_alcance'' then return f_alcance(a);\n  when ''api_alcanceGuardar'' then return f_alcance_guardar(a);\n', '');
  execute d;
end $$;
drop function if exists f_alcance(jsonb);
drop function if exists f_alcance_guardar(jsonb);
drop table if exists tpg_alcance;
