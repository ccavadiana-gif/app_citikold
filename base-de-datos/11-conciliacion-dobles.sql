-- Conciliación: cuadre entre los viajes de la app y las filas del reporte de TPG
do $mig$
declare d text; nuevo text;
begin
  nuevo := $q$'dup', (with ap as (select c, count(*) a from cc_app(lu) group by 1),
      t as (select contenedor c, count(*) n from tpg_reporte where semana = lu group by 1),
      j as (select coalesce(ap.c, t.c) c, coalesce(a, 0) a, coalesce(n, 0) n from ap full join t on ap.c = t.c)
    select jsonb_build_object('app', coalesce(sum(a), 0), 'soloApp', coalesce(sum(a) filter (where n = 0), 0),
      'masTpgC', count(*) filter (where a > 0 and n > a), 'masTpg', coalesce(sum(n - a) filter (where a > 0 and n > a), 0),
      'masAppC', count(*) filter (where a > 0 and n > 0 and a > n), 'masApp', coalesce(sum(a - n) filter (where a > 0 and n > 0 and a > n), 0),
      'soloTpgC', count(*) filter (where a = 0), 'soloTpgF', coalesce(sum(n) filter (where a = 0), 0),
      'filas', coalesce(sum(n), 0), 'conts', count(*) filter (where n > 0)) from j), $q$;
  d := pg_get_functiondef('public.f_conciliacion(text)'::regprocedure);
  d := regexp_replace(d, '''dup'', .*?(?=''soloApp'', soloapp)', replace(nuevo, '\', '\\'), 's');
  execute d;
end
$mig$;
notify pgrst, 'reload schema';
