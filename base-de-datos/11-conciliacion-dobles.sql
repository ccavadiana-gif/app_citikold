-- Conciliación: cuántos contenedores TPG cobró en 2 o más filas (viajes que cuenta doble)
do $mig$
declare d text;
begin
  d := pg_get_functiondef('public.f_conciliacion(text)'::regprocedure);
  if position('''dup''' in d) = 0 then
    d := replace(d, '''soloApp'', soloapp',
      '''dup'', (select jsonb_build_object(''conts'', count(*), ''filas'', coalesce(sum(n), 0), ''dobles'', count(*) filter (where n >= 2), ''extra'', coalesce(sum(n - 1) filter (where n >= 2), 0), ''dobles_app'', count(*) filter (where n >= 2 and exists (select 1 from cc_app(lu) a where a.c = q.contenedor)))
                   from (select contenedor, count(*) n from tpg_reporte where semana = lu group by contenedor) q), ''soloApp'', soloapp');
    execute d;
  end if;
end
$mig$;
notify pgrst, 'reload schema';
