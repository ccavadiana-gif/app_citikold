-- Rollback de 31: quita las fotos de tanqueo (se pierden las fotos guardadas) y los 4 casos de api_core
do $$
declare d text := pg_get_functiondef('public.api_core(text,jsonb)'::regprocedure); l text;
begin
  foreach l in array array['api_tanqueoFoto','api_tanqueosPend','api_tanqueosLista','api_tanqueoFotoVer'] loop
    d := regexp_replace(d, E'  when ''' || l || E''' then return [a-z_]+\\(a\\);\\n', '', 'g');
  end loop;
  execute d;
end $$;
drop function if exists f_tanqueo_foto(jsonb);
drop function if exists f_tanqueos_pend(jsonb);
drop function if exists f_tanqueos_lista(jsonb);
drop function if exists f_tanqueo_foto_ver(jsonb);
drop function if exists f_tanqueo_fotos_purgar(int);
drop table if exists tanqueo_fotos;
alter table tanqueos drop column if exists foto;
