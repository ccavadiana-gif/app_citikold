-- 30 · Mantenimiento: solo placas del proyecto TPG o que han participado en él (viajes en TPG).
-- Antes mostraba todas las placas habilitadas (TPG, FULL y VACIO). Es una función de solo lectura; se puede revertir con el archivo -rollback.
create or replace function public.f_mantenimiento()
 returns jsonb
 language plpgsql
 stable
 set search_path to 'public', 'extensions'
as $function$
declare res jsonb;
begin
  with j as (select * from jornadas order by creado desc limit 3000),
  lec as (
    select distinct on (placa) placa, km, hor from (
      select placa, km_ini km, hor_ini hor, inicio t from j where placa <> '' and km_ini is not null and hor_ini is not null
      union all
      select placa, km_fin, hor_fin, fin from j where placa <> '' and km_fin is not null and hor_fin is not null and fin is not null) x
    order by placa, t desc),
  pri as (select distinct on (placa) placa, km_ini km, hor_ini hor, inicio t from j
           where placa <> '' and km_ini is not null and hor_ini is not null order by placa, inicio),
  par as (select * from paradas order by creado desc limit 3000),
  part as (select distinct trim(placa) placa from viajes where upper(proyecto) = 'TPG' and trim(placa) <> ''),
  pl as (select trim(p.placa) placa from placas p
          where upper(trim(p.proyecto)) = 'TPG' and p.habilitada
             or trim(p.placa) in (select placa from part))
  select jsonb_build_object(
    'hoy', iso(now()),
    'placas', coalesce(jsonb_agg(jsonb_build_object(
        'placa', pl.placa, 'km', l.km, 'hor', l.hor, 'desde', coalesce(iso(f.t), ''),
        'kmUso', case when l.km is not null and f.km is not null then l.km - f.km else 0 end,
        'hUso', case when l.hor is not null and f.hor is not null then l.hor - f.hor else 0 end,
        'hMant', (select round(coalesce(sum(greatest(0, extract(epoch from coalesce(x.fin, now()) - x.inicio))), 0) / 3600 * 10) / 10
                    from par x where x.placa = pl.placa and x.inicio > now() - interval '30 days'
                     and x.motivo in ('Unidad dañada','Esperando rescate o mecánico','Mantenimiento programado')),
        'plan', (select coalesce(jsonb_agg(jsonb_build_object('k', m.tarea, 'cadaKm', m.cada_km, 'cadaH', m.cada_hor,
                    'ultKm', m.ult_km, 'ultH', m.ult_hor, 'vence', m.vence)), '[]')
                   from mantenimiento m where upper(trim(m.placa)) = upper(pl.placa) and trim(m.tarea) <> ''))), '[]'),
    'ot', (select coalesce(jsonb_agg(jsonb_build_object('placa', x.placa, 'falla', x.motivo || case when x.detalle <> '' then ': ' || x.detalle else '' end,
             'inicio', ms(x.inicio))), '[]')
           from par x where x.estado = 'abierta' and x.motivo in ('Unidad dañada','Esperando rescate o mecánico')
             and trim(x.placa) in (select placa from pl)),
    'conPlan', exists (select 1 from mantenimiento m join pl on upper(trim(m.placa)) = upper(pl.placa)))
    into res
    from pl left join lec l on l.placa = pl.placa left join pri f on f.placa = pl.placa;
  return res;
end $function$;
