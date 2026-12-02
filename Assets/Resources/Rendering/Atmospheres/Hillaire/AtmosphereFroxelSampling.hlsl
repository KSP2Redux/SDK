#ifndef KSP2_ATMOSPHERE_FROXEL_SAMPLING_INCLUDED
#define KSP2_ATMOSPHERE_FROXEL_SAMPLING_INCLUDED

#define KSP2_ATMOSPHERE_FROXEL_SIZE 32

// Every ray has its own entry and exit. Starting the grid at the entry leaves no slices in vacuum.
bool AtmosphereFroxelInterval(float3 cameraKm, float3 direction, float radius, out float start, out float end)
{
    float along = dot(cameraKm, direction);
    float3 perpendicular = cameraKm - direction * along;
    float discriminant = radius * radius - dot(perpendicular, perpendicular);
    float halfChord = sqrt(max(discriminant, 0.0));
    start = max(0.0, -along - halfChord);
    end = -along + halfChord;
    return discriminant > 0.0 && end > start;
}

float AtmosphereFroxelGroundDistance(float3 cameraKm, float3 direction, float radius)
{
    float along = dot(cameraKm, direction);
    float3 perpendicular = cameraKm - direction * along;
    float discriminant = radius * radius - dot(perpendicular, perpendicular);
    return discriminant > 0.0 ? -along - sqrt(discriminant) : -1.0;
}

float AtmosphereFroxelDepth(uint slice, float start, float end)
{
    float depth = (float)slice / (KSP2_ATMOSPHERE_FROXEL_SIZE - 1);
    return lerp(start, end, depth * depth);
}

#if !defined(KSP2_ATMOSPHERE_VIEW_COMPUTE)
Texture3D<float4> _AtmosphereFroxelRadiance;
Texture3D<float3> _AtmosphereFroxelOpticalDepth;

bool AtmosphereSampleFroxel(float2 uv, float distance, float start, float end, bool hitsGround,
    out float3 radiance, out float3 transmittance)
{
    radiance = 0.0;
    transmittance = 1.0;
    if (distance <= start || distance > end || any(uv < 0.0) || any(uv > 1.0))
        return false;

    float slice = sqrt(saturate((distance - start) / (end - start))) * (KSP2_ATMOSPHERE_FROXEL_SIZE - 1);
    // The first interval is particularly sensitive to interpolation over nearby, nearly clear foreground.
    if (slice < 1.0)
        return false;

    float3 texel = float3(uv * (KSP2_ATMOSPHERE_FROXEL_SIZE - 1), slice);
    float3 uvw = (texel + 0.5) / KSP2_ATMOSPHERE_FROXEL_SIZE;
    float4 sampleData = _AtmosphereFroxelRadiance.SampleLevel(sampler_LinearClamp, uvw, 0.0);
    // Do not interpolate two rays with different endpoints across a silhouette.
    if (sampleData.a != (hitsGround ? -1.0 : 1.0))
        return false;

    radiance = sampleData.rgb;
    // R11G11B10 retains more precision here than it does for transmittance near one.
    transmittance = exp2(-_AtmosphereFroxelOpticalDepth.SampleLevel(sampler_LinearClamp, uvw, 0.0));
    return true;
}
#endif

#endif
