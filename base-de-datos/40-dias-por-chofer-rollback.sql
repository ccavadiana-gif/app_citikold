-- Rollback de 40-dias-por-chofer.sql: quita el caso de api_core y la función. No hay datos que revertir.
do $$
declare d text := pg_get_functiondef('public.api_core(text,jsonb)'::regprocedure);
begin
  d := replace(d, E'''api_conciliacionViajes'',''api_diasChofer'',''api_logError''', E'''api_conciliacionViajes'',''api_logError''');
  d := replace(d, E'  when ''api_diasChofer'' then return f_dias_chofer(a);\n', '');
  execute d;
end $$;
drop function if exists f_dias_chofer(jsonb);
