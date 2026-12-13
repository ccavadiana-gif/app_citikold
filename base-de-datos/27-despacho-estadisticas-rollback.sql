-- Rollback de 27: quita 'estadisticas' del rol despacho.
do $$
declare d text := pg_get_functiondef('public.auth(text,text)'::regprocedure);
begin
  execute replace(d, E'''paradaCerrarAdmin'',''estadisticas'']', E'''paradaCerrarAdmin'']');
end $$;
