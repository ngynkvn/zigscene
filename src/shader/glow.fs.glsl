// Fast 9-tap radial bright-pass bloom / glow TOP. Shared GLSL 330 / ES 1.00 body.
uniform sampler2D texture0;
uniform vec4 colDiffuse;
uniform vec2 texelSize;
uniform vec4 glowParams; // x=threshold (0..1), y=intensity (0..2.5), z=radius (1..8), w=unused

vec3 brightPass(vec4 s, float thresh)
{
    vec3 c = s.rgb * step(0.001, s.a);
    float luma = dot(c, vec3(0.2126, 0.7152, 0.0722));
    float gain = smoothstep(thresh, thresh + 0.35, luma);
    return c * gain;
}

void main()
{
    vec4 base = texture(texture0, fragTexCoord);
    float thresh = glowParams.x;
    float intensity = glowParams.y;
    vec2 stepUv = texelSize * glowParams.z;

    vec3 acc = brightPass(base, thresh) * 0.24;
    acc += brightPass(texture(texture0, fragTexCoord + vec2(stepUv.x, 0.0)), thresh) * 0.12;
    acc += brightPass(texture(texture0, fragTexCoord - vec2(stepUv.x, 0.0)), thresh) * 0.12;
    acc += brightPass(texture(texture0, fragTexCoord + vec2(0.0, stepUv.y)), thresh) * 0.12;
    acc += brightPass(texture(texture0, fragTexCoord - vec2(0.0, stepUv.y)), thresh) * 0.12;
    acc += brightPass(texture(texture0, fragTexCoord + stepUv * 1.4), thresh) * 0.07;
    acc += brightPass(texture(texture0, fragTexCoord - stepUv * 1.4), thresh) * 0.07;
    acc += brightPass(texture(texture0, fragTexCoord + vec2(stepUv.x, -stepUv.y) * 1.4), thresh) * 0.07;
    acc += brightPass(texture(texture0, fragTexCoord + vec2(-stepUv.x, stepUv.y) * 1.4), thresh) * 0.07;

    vec3 bloom = acc * intensity;
    vec3 rgb = clamp(base.rgb + bloom, 0.0, 1.0);
    float alpha = max(base.a, max(rgb.r, max(rgb.g, rgb.b)));
    finalColor = vec4(rgb, alpha) * colDiffuse;
}
