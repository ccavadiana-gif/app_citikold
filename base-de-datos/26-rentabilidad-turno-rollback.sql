-- Rollback de 26-rentabilidad-turno.sql (correr en domingo, por tocar api_core).
do $$
declare d text := pg_get_functiondef('public.api_core(text,jsonb)'::regprocedure);
begin
  d := replace(d, E'''api_estadisticas'',''api_rentabTurno'',''api_mantenimiento''', E'''api_estadisticas'',''api_mantenimiento''');
  d := replace(d, E'  when ''api_rentabTurno'' then return f_rentab_turno(a);\n', '');
  d := replace(d, E'  when ''api_rentabTurnoPar'' then return f_rentab_turno_par(a);\n', '');
  execute d;
end $$;
drop function if exists f_rentab_turno(jsonb);
drop function if exists f_rentab_turno_par(jsonb);
drop function if exists rt_par();
drop function if exists rt_par_def();
-- Opcional: borrar los parámetros guardados
-- update config set datos = datos - 'rentabTurno' where id = 1;
