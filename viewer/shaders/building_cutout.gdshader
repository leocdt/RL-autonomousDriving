// Bâti procédural, éléments ajourés (garde-corps en fer forgé, clôtures) : découpe par discard.
shader_type spatial;
render_mode diffuse_burley, specular_schlick_ggx, cull_disabled;

#define CUTOUT
#include "res://shaders/building_common.gdshaderinc"
