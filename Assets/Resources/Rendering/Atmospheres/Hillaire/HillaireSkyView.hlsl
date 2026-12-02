#ifndef KSP2_HILLAIRE_SKY_VIEW_INCLUDED
#define KSP2_HILLAIRE_SKY_VIEW_INCLUDED

#define HILLAIRE_SKY_WIDTH 192
#define HILLAIRE_SKY_HEIGHT 108

float3 HillaireSkyAzimuthAxis(float3 up, float3 sun)
{
    float3 axis = sun - up * dot(up, sun);
    if (dot(axis, axis) < 1e-8)
        axis = cross(up, abs(up.y) < 0.9 ? float3(0, 1, 0) : float3(1, 0, 0));
    return normalize(axis);
}

float HillaireHorizonCosine(float radius, float sphereRadius)
{
    float ratio = min(1.0, sphereRadius / radius);
    return -sqrt(saturate(1.0 - ratio * ratio));
}

// Each half is parameterized independently so bilinear filtering never crosses the ground horizon.
float3 HillaireSkyDirection(uint2 texel, float3 cameraKm, float3 sun)
{
    float radius = length(cameraKm);
    float3 up = cameraKm / radius;
    float3 right = HillaireSkyAzimuthAxis(up, sun);
    float3 forward = cross(up, right);
    float horizon = HillaireHorizonCosine(radius, _HillaireBottomRadius);
    float top = radius > _HillaireTopRadius ? HillaireHorizonCosine(radius, _HillaireTopRadius) : 1.0;
    const uint halfHeight = HILLAIRE_SKY_HEIGHT / 2;
    float v = (float)(texel.y % halfHeight) / (halfHeight - 1);
    bool above = texel.y >= halfHeight;
    float mu = lerp(horizon, above ? top : -1.0, v * v);
    float u = (float)texel.x / (HILLAIRE_SKY_WIDTH - 1);
    float angle = u * u * HILLAIRE_PI;
    return up * mu + (right * cos(angle) + forward * sin(angle)) * sqrt(saturate(1.0 - mu * mu));
}

float2 HillaireSkyUV(float3 direction, float3 cameraKm, float3 sun)
{
    float radius = length(cameraKm);
    float3 up = cameraKm / radius;
    float horizon = HillaireHorizonCosine(radius, _HillaireBottomRadius);
    float top = radius > _HillaireTopRadius ? HillaireHorizonCosine(radius, _HillaireTopRadius) : 1.0;
    float mu = dot(direction, up);
    bool above = mu >= horizon;
    float v = sqrt(saturate(abs(mu - horizon) / max(1e-6, abs((above ? top : -1.0) - horizon))));
    float3 horizontal = direction - mu * up;
    float3 azimuthAxis = HillaireSkyAzimuthAxis(up, sun);
    // atan2 keeps the angular precision of the texels concentrated toward the sun.
    float angle = dot(horizontal, horizontal) > 1e-12
        ? atan2(length(cross(horizontal, azimuthAxis)), dot(horizontal, azimuthAxis)) : 0.0;
    float u = sqrt(angle / HILLAIRE_PI);
    const float halfHeight = HILLAIRE_SKY_HEIGHT / 2;
    return float2((0.5 + u * (HILLAIRE_SKY_WIDTH - 1)) / HILLAIRE_SKY_WIDTH,
        (0.5 + (above ? halfHeight : 0.0) + v * (halfHeight - 1)) / HILLAIRE_SKY_HEIGHT);
}

#endif
