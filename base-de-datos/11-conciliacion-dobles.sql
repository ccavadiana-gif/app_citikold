-- Conciliación: cuadre entre los viajes de la app y las filas del reporte de TPG (clave 'dup')
do $mig$
declare d text; nuevo text;
begin
  nuevo := $q$'dup', (with zap as (select zz.c as xc, count(*) as xa from cc_app(lu) zz group by 1),
      zt as (select r.contenedor as xc, count(*) as xn from tpg_reporte r where r.semana = lu group by 1),
      zj as (select coalesce(zap.xc, zt.xc) as xc, coalesce(zap.xa, 0) as xa, coalesce(zt.xn, 0) as xn from zap full join zt on zap.xc = zt.xc)
    select jsonb_build_object('app', coalesce(sum(xa), 0), 'soloApp', coalesce(sum(xa) filter (where xn = 0), 0),
      'masTpgC', count(*) filter (where xa > 0 and xn > xa), 'masTpg', coalesce(sum(xn - xa) filter (where xa > 0 and xn > xa), 0),
      'masAppC', count(*) filter (where xa > 0 and xn > 0 and xa > xn), 'masApp', coalesce(sum(xa - xn) filter (where xa > 0 and xn > 0 and xa > xn), 0),
      'soloTpgC', count(*) filter (where xa = 0), 'soloTpgF', coalesce(sum(xn) filter (where xa = 0), 0),
      'filas', coalesce(sum(xn), 0), 'conts', count(*) filter (where xn > 0)) from zj), $q$;
  d := pg_get_functiondef('public.f_conciliacion(text)'::regprocedure);
  if position('''dup''' in d) > 0 then
    d := regexp_replace(d, '''dup'', .*?(?=''soloApp'', soloapp)', replace(nuevo, '\', '\\'), 's');
  else
    d := replace(d, '''soloApp'', soloapp', nuevo || ' ''soloApp'', soloapp');
  end if;
  execute d;
end
$mig$;
notify pgrst, 'reload schema';
