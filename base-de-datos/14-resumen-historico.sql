-- Histórico Forms en modo resumen: turnos trabajados, días trabajados, primer y último día, por unidad, por chofer y por día.
-- El detalle viaje por viaje solo se envía cuando se pide (botón «Ver viajes» o Excel): {detalle:true}; con {detalle:false} no se envía.
-- Solo consulta. Reemplaza f_historico_forms (de 12-historico-forms.sql); no toca ninguna otra función ni tabla.
-- Días por día operativo (como en la app: el nocturno de la madrugada cuenta en el día en que empezó el turno).
-- Turno trabajado = combinación de día + turno + unidad con al menos un viaje (por chofer: día + turno).

create or replace function f_historico_forms(o jsonb) returns jsonb language plpgsql stable as $$
declare
  d1 date := nullif(o ->> 'desde', '')::date;
  d2 date := nullif(o ->> 'hasta', '')::date;
  pl text := upper(trim(coalesce(o ->> 'placa', '')));
  ch text := upper(trim(coalesce(o ->> 'chofer', '')));
  ct text := norm(o ->> 'contenedor');
  det boolean := (o ->> 'detalle')::boolean;   -- null = pantalla anterior: se envían los 3000 más recientes como antes
  r jsonb;
begin
  with b as (
    -- día operativo (igual que en la app): un viaje nocturno de la madrugada cuenta en el día en que empezó el turno
    select h.*, (h.fecha at time zone 'America/Guayaquil')::date
                - case when h.turno = 'Nocturno' and extract(hour from h.fecha at time zone 'America/Guayaquil') < 12 then 1 else 0 end as dia,
           coalesce(nullif(h.chofer, ''), h.chofer_form) as chof
    from historico_forms h
  ), f as (
    select h.* from b h
    where (d1 is null or h.dia >= d1)
      and (d2 is null or h.dia <= d2)
      and (pl = '' or h.placa = pl)
      and (ch = '' or upper(h.chofer) like '%' || ch || '%' or upper(h.chofer_form) like '%' || ch || '%')
      and (ct = '' or norm(h.contenedor) like '%' || ct || '%')
  )
  select jsonb_build_object(
    'rango', (select jsonb_build_object('min', min(dia), 'max', max(dia)) from b),
    'placas', (select coalesce(jsonb_agg(distinct placa order by placa), '[]') from historico_forms),
    'tot', (select jsonb_build_object('viajes', count(*), 'unidades', count(distinct placa), 'choferes', count(distinct chof),
                                      'dias', count(distinct dia), 'repetidos', count(*) filter (where repetido),
                                      'turnos', count(distinct (dia, turno, placa)),
                                      'turnosD', count(distinct (dia, turno, placa)) filter (where turno = 'Diurno'),
                                      'turnosN', count(distinct (dia, turno, placa)) filter (where turno = 'Nocturno'),
                                      'primero', min(dia), 'ultimo', max(dia)) from f),
    'porPlaca', (select coalesce(jsonb_agg(x order by x.viajes desc), '[]') from
                  (select placa, count(*) viajes, count(distinct (dia, turno)) turnos, count(distinct dia) dias,
                          min(dia) primero, max(dia) ultimo, jsonb_agg(distinct dia order by dia) lista from f group by placa) x),
    'porChofer', (select coalesce(jsonb_agg(x order by x.viajes desc), '[]') from
                  (select chof chofer, count(*) viajes, count(distinct (dia, turno)) turnos, count(distinct dia) dias, count(distinct placa) unidades,
                          min(dia) primero, max(dia) ultimo, jsonb_agg(distinct dia order by dia) lista from f group by chof) x),
    'porDia', (select coalesce(jsonb_agg(x order by x.dia), '[]') from
                  (select dia, count(*) viajes, count(distinct placa) unidades, count(distinct (turno, placa)) turnos from f group by dia) x),
    'detalle', coalesce(det, true),
    'filas', case when det is false then '[]'::jsonb else
             (select coalesce(jsonb_agg(jsonb_build_object('fecha', ms(fecha), 'dia', dia, 'placa', placa, 'chofer', chof, 'turno', turno, 'medida', medida,
                                      'contenedor', contenedor, 'origen', origen, 'destino', destino, 't2', ms(t2), 't6', ms(t6),
                                      'obs', observacion, 'rep', repetido) order by fecha desc), '[]')
              from (select * from f order by fecha desc limit case when det then null else 3000 end) y) end
  ) into r;
  return r;
end $$;
revoke all on function f_historico_forms(jsonb) from public, anon, authenticated;
