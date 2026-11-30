// Two-input TOP compositor (Over, Add, Screen, Multiply, Difference). Shared GLSL 330 / ES 1.00 body.
uniform sampler2D texture0;
uniform sampler2D texB;
uniform vec4 colDiffuse;
uniform vec4 compParams; // x=mode (0=Over, 1=Add, 2=Screen, 3=Multiply, 4=Diff), y=opacity (0..1), z=missing base, w=unused

void main()
{
    vec4 a = texture(texture0, fragTexCoord);
    vec4 b = texture(texB, fragTexCoord);
    float op = clamp(compParams.y, 0.0, 1.0);
    float ba = b.a * op;
    if (compParams.z > 0.5) a = vec4(0.0);
    float alpha = ba + a.a * (1.0 - ba);
    vec3 base = a.rgb / max(a.a, 0.00001);
    vec3 top = b.rgb / max(b.a, 0.00001);
    int mode = int(compParams.x + 0.5);
    vec3 blend = top;
    if (mode == 1) blend = min(base + top, vec3(1.0));
    if (mode == 2) blend = base + top - base * top;
    if (mode == 3) blend = base * top;
    if (mode == 4) blend = abs(base - top);
    vec3 rgb = a.rgb * (1.0 - ba) + b.rgb * op * (1.0 - a.a) + blend * a.a * ba;
    finalColor = vec4(rgb, alpha) * colDiffuse;
}
