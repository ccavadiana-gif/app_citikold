-- Rollback de 43-lecturas-turno.sql: quita los casos de api_core y las funciones. No hay datos que revertir
-- (las correcciones ya hechas con f_lectura_corregir quedan en la tabla auditoria con el valor anterior y el nuevo).
do $$
declare d text := pg_get_functiondef('public.api_core(text,jsonb)'::regprocedure);
begin
  d := replace(d, E'''api_diasChofer'',''api_lecturasTurno'',', E'''api_diasChofer'',');
  d := replace(d, E'  when ''api_lecturasTurno'' then return f_lecturas_turno(a);\n  when ''api_lecturaCorregir'' then return f_lectura_corregir(a);\n', '');
  execute d;
end $$;
drop function if exists f_lectura_corregir(jsonb);
drop function if exists f_lecturas_turno(jsonb);
drop function if exists lec_corr(jsonb, text, numeric);
