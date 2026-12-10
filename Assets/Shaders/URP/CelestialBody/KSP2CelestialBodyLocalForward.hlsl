// KSP2CelestialBodyLocalForward.hlsl
//
// ForwardLit pass of CelestialBody_Local. The stock shader filled the deferred GBuffer in up to
// three draws per triangle: a base pass (stock passes 1-3, picked per triangle by its decal zone
// bit) and one additive pass per biome channel the triangle touches (passes 4-7 single-axis
// triplanar on flat triangles, passes 8-11 3-axis triplanar on the rest), blended as
//   RT0 diffuse + occlusion    One One          (UNORM, clamped per blend)
//   RT1 specular + smoothness  Zero One, One One (specular stays the base pass's)
//   RT2 normal + projRatio     SrcAlpha OneMinusSrcAlpha, alpha = the biome's projRatio
//   RT3 ambient + emission     One One
// Unity's deferred passes then added the direct lights (BRDF1) and the reflection probe specular.
// This pass runs the base and the biome contributions in the same order, accumulates the same
// values with the same blend arithmetic, and lights the result once with the KSP2 BRDF helpers:
// KSP2_DirectLighting for the URP main and Forward+ lights, the specular half of
// KSP2_IndirectLighting for the reflection, and the accumulated RT3 for ambient and emission
// (the terrain bakes its own SH and spherical-gaussian ambient there, so KSP2_Shade's ambient
// term is not used).

#ifndef KSP2_CELESTIALBODY_LOCAL_FORWARD_INCLUDED
#define KSP2_CELESTIALBODY_LOCAL_FORWARD_INCLUDED

#include "../Include/KSP2Lighting.hlsl"
#include "../Include/KSP2DetailSampling.hlsl"
#if defined(KSP2_GBUFFER_PASS)
    #include "../Include/KSP2GBuffer.hlsl"
#endif

SAMPLER(sampler_PackedScaledTex);
float _PqsUsePackedMipSampler;
float _PqsDetailTopMipIsOneTexel;
StructuredBuffer<uint> _PqsCascadeTriangles;
int _PqsCascadeRange;
// Redux: TriplanarBasis * _PQSToLocal, worked out on the CPU by PQSRenderer. Zero where nothing set it, which the
// pixel code reads as its [3][3] element below 0.5 and falls back to the product.
float4x4 _PqsWorldToTriplanar;

struct CBLForwardVaryings
{
    float4 positionCS   : SV_POSITION;
    float  clipDist     : SV_ClipDistance0;
    float4 uv           : TEXCOORD0;    // xy the mesh UV, zw the eclipse terms' xy for CBL_AmbientEclipse
    float3 positionWS   : TEXCOORD1;
    float3 normalWS     : TEXCOORD2;    // geometric normal
    float3 normalOS     : TEXCOORD3;    // PQS-space normal, drives the triplanar weights
    float3 shL2         : TEXCOORD4;    // SH L2 band at the geometric normal, as the stock vertex stage did
    float4 screenPos    : TEXCOORD5;    // prepass target UV = xy / z, w the eclipse terms' z
    nointerpolation uint2 triangleInfo : TEXCOORD6;  // x bucketing flags, y packed decal slots
    float3 tangentWS    : TEXCOORD7;
    float3 bitangentWS  : TEXCOORD8;
};

CBLForwardVaryings CBL_ForwardVertex(uint vertexID : SV_VertexID)
{
    if (_PqsCascadeRange != 0)
    {
        uint triangleIndex = vertexID / 3u;
        uint slot = _PqsCascadeRange < 0 ? triangleIndex : uint(_PqsCascadeRange) - 1u - triangleIndex;
        vertexID = 3u * _PqsCascadeTriangles[slot] + vertexID % 3u;
    }
    QuadMeshData q = CBL_FetchVisibleVertex(vertexID);
    // Do this before anything else to keep register usage down.
    float3 eclipseTerms = KSP2_EclipseLocalOtherBodiesTerms(q.position);
    uint flags = CBL_TriangleFlags(vertexID);
    CBLFrame frame = CBL_BuildFrame(q);

    CBLForwardVaryings o;
    o.positionCS = TransformWorldToHClip(q.position);
    o.screenPos.xyz = CBL_PrepassScreenPos(o.positionCS);
    o.clipDist = CBL_ClipDistance(flags, CBL_ZONE_MASK);
    o.uv = float4(q.uv, eclipseTerms.xy);
    o.positionWS = q.position;
    o.normalWS = frame.normalWS;
    o.tangentWS = frame.tangentWS;
    o.bitangentWS = frame.bitangentWS;
    o.normalOS = q.normal;
    o.shL2 = SHEvalLinearL2(frame.normalWS, unity_SHBr, unity_SHBg, unity_SHBb, unity_SHC);
    o.triangleInfo = uint2(flags, BucketedQuadInfoDecalIndices[vertexID / 3u]);
    o.screenPos.w = eclipseTerms.z;
    return o;
}

// Get the ambient eclipse occlusion.
float CBL_AmbientEclipse(CBLForwardVaryings i)
{
    return KSP2_EclipseLocalOtherBodiesFromTerms(float3(i.uv.zw, i.screenPos.w), i.positionWS);
}

//
// GBuffer emulation
//
struct CBLGBuffer
{
    float3 diffuse;
    float  occlusion;
    float3 specular;
    float  smoothness;
    float3 normalEncoded;   // n * 0.5 + 0.5, as stored in RT2
    float3 emission;        // RT3: ambient + emission
};

//
// Base pass (stock passes 1-3): scaled-space maps, prepass normal, decal albedo
//
#if !defined(PQS_SCALED_ONLY)
// Stock BlendDecal: lerps the tinted decal albedo into the running albedo in passes 2 and 3 only.
// The Redux deferred port left this step out.
float3 CBL_BlendDecalAlbedo(uint slot, bool checkActive, float3 localPos, float3 localPosDdx, float3 localPosDdy,
                            float3 albedo, float decalFade)
{
    DecalInstance decal = decalInstances[slot];
    if (checkActive && decal.useDecalTexturing != 1)
        return albedo;
    float2 decalLocal = CBL_DecalLocal(decal, float4(localPos, 1.0));
    if (length(localPos - decal.position) >= SphereRadius || abs(decalLocal.x) >= 0.5 || abs(decalLocal.y) >= 0.5)
        return albedo;

    float2 decalUV = saturate(decalLocal + 0.5);
    float decalIndex = (float)decal.index;
    float2 uvDdx, uvDdy;
    CBL_DecalUVGradients(decal, localPosDdx, localPosDdy, uvDdx, uvDdy);
    float4 decalColor = SAMPLE_TEXTURE2D_ARRAY_GRAD(_DecalAlbedo, sampler_LinearRepeat, decalUV, decalIndex, uvDdx, uvDdy);
    float alphaMask = (decal.UseTextureAlphaMask != 0)
        ? SAMPLE_TEXTURE2D_ARRAY_GRAD(_DecalAlphaMask, sampler_LinearRepeat, decalUV, decalIndex, uvDdx, uvDdy).x
        : 1.0;
    float alpha = (decal.UseTextureHeightmapFade != 0)
        ? alphaMask * min(2.0 * CBL_DecalEdgeFade(decal, decalUV), 1.0)
        : alphaMask;
    return lerp(albedo, decalColor.rgb * decal.TintColor.rgb, decalFade * decal.AlbedoOpacity * alpha);
}
#endif

CBLGBuffer CBL_BasePass(CBLForwardVaryings i, float3 prepassNormal, float cameraDist, float3 localPos, float4 biomeMask,
                        float ambientEclipse, out float2 resampleOp, out float baseNormalFade,
                        out float3 shLight, out float3 atmosSpec)
{
    float2 uv = i.uv.xy;
    float4 albedoSample = SAMPLE_TEXTURE2D(_AlbedoScaledTex, sampler_LinearRepeat, uv);
    float4 packedSample;
    bool needsPackedFootprint = false;
    [branch]
    if (_PqsUsePackedMipSampler > 0.5)
    {
        packedSample = SAMPLE_TEXTURE2D(_PackedScaledTex, sampler_PackedScaledTex, uv);
    }
    else
    {
        packedSample = SAMPLE_TEXTURE2D(_PackedScaledTex, sampler_LinearRepeat, uv);
        uint packedWidth, packedHeight, packedMipCount;
        _PackedScaledTex.GetDimensions(0, packedWidth, packedHeight, packedMipCount);
        needsPackedFootprint = packedMipCount <= 1 && (packedWidth > 1 || packedHeight > 1);
    }
    // Redux: the emission is scaled by _EmissionScale, so a zero scale needs no fetch.
    float4 emissionSample = 0.0;
    [branch]
    if (_EmissionScale != 0.0)
        emissionSample = SAMPLE_TEXTURE2D(_EmissionScaledTex, sampler_LinearRepeat, uv);

    // Uncached packed maps without mips still average smoothness over the pixel footprint.
#if defined(PQS_SCALED_ONLY)
    const float packedFade = 1.0;
#else
    float packedFade = CBL_RampFade(cameraDist, _PackedScaledFadeParams);
#endif
    float scaledSmoothness = packedSample.w;
    float2 uvDx = ddx(uv);
    float2 uvDy = ddy(uv);
    [branch]
    if (needsPackedFootprint && packedFade > 0.0)
    {
        scaledSmoothness = 0.0;
        [unroll]
        for (int y = 0; y < 4; ++y)
        {
            [unroll]
            for (int x = 0; x < 4; ++x)
            {
                float2 footprintOffset = uvDx * ((x + 0.5) * 0.25 - 0.5) + uvDy * ((y + 0.5) * 0.25 - 0.5);
                scaledSmoothness += SAMPLE_TEXTURE2D_GRAD(_PackedScaledTex, sampler_LinearRepeat, uv + footprintOffset, uvDx, uvDy).w;
            }
        }
        scaledSmoothness *= 0.0625;
    }

    resampleOp = CBL_ResampleOpacity(min(cameraDist * 2e-5, 1.0), _DistanceResampleFadeRangesNeg, _DistanceResampleFadeRangesPos,
        _DistanceResampleAlbedoOpacity, _DistanceResampleNormalOpacity);
    float normalResample = resampleOp.y;
    baseNormalFade = 0.0;
#if defined(PQS_SCALED_ONLY)
    float3 albedo = albedoSample.xyz;
    float3 worldNormal = prepassNormal;
    float metallic = packedSample.x;
    float occlusion = packedSample.y;
    float smoothness = scaledSmoothness;
    const float emissionFade = 1.0;
#else
    float albedoFade = CBL_RampFade(cameraDist, _AlbedoScaledFadeParams);
    float emissionFade = CBL_RampFade(cameraDist, _EmissionScaledFadeParams);
    float albedoResample = resampleOp.x;
    float3 scaledAlbedo = albedoFade * albedoSample.xyz;
    float3 albedo = lerp(scaledAlbedo, 0.0, albedoResample * (1.0 - albedoFade));

    // Prepass normal, shortened toward the geometry at range (direction unchanged).
    baseNormalFade = normalResample * (1.0 - CBL_RampFade(cameraDist, _NormalScaledFadeParams));
    float3 worldNormal = prepassNormal - 0.5 * baseNormalFade * prepassNormal;

    // Packed map: R metallic, G occlusion, B emission, A smoothness.
    float packedResample = normalResample * (1.0 - packedFade);
    float packedScale = packedFade * (1.0 - packedResample);
    float metallic = packedScale * packedSample.x;
    float occlusion = packedScale * packedSample.y;
    float smoothness = packedScale * scaledSmoothness;

    // Decal albedo on triangles bucketed with one to four decals (packed slots) or more (full list).
    uint flags = i.triangleInfo.x;
    float3 localPosDdx = ddx(localPos);
    float3 localPosDdy = ddy(localPos);
    [branch]
    if ((flags & (CBL_ZONE_4_DECALS | CBL_ZONE_INF_DECALS)) != 0u)
    {
        float decalFade = CBL_DecalFade(cameraDist);
        if ((flags & CBL_ZONE_4_DECALS) != 0u)
        {
            uint triangleData = i.triangleInfo.y;
            [unroll]
            for (uint d = 0u; d < 4u; d++)
            {
                uint slot = (triangleData >> (d * 8u)) & 0xFFu;
                [branch]
                if (slot != 0xFFu)
                    albedo = CBL_BlendDecalAlbedo(slot, false, localPos, localPosDdx, localPosDdy, albedo, decalFade);
            }
        }
        else
        {
            uint count = (uint)max(decalInstanceCount, 0.0);
            [loop]
            for (uint d = 0u; d < count; d++)
                albedo = CBL_BlendDecalAlbedo(d, true, localPos, localPosDdx, localPosDdy, albedo, decalFade);
        }
    }
#endif

    // Ambient: SH at the prepass normal plus the vertex L2 term, plus the atmosphere SG lobes, in the other bodies'
    // eclipse (CBL_AmbientEclipse) as the sun is (#2341). The emission keeps its own light.
    float projRatio = biomeMask.x / max(dot(biomeMask, 1.0), 0.001);
    shLight = CBL_AmbientSH(worldNormal, i.shL2);
    atmosSpec = KSP2_SphericalGaussianAmbient(worldNormal);
    float3 emissionContrib = (emissionFade * normalResample) * (emissionFade * (emissionSample.xyz * _EmissionScale));
    float3 lighting = emissionContrib * (packedFade * packedSample.z)
                    + (shLight * (occlusion + (1.0 - projRatio) * occlusion) + atmosSpec) * albedo * ambientEclipse;

    CBLGBuffer gb;
    gb.diffuse = saturate(albedo * (0.96 - 0.96 * metallic));
    gb.occlusion = saturate(occlusion);
    gb.specular = saturate(lerp(0.04, albedo, metallic));
    gb.smoothness = saturate(smoothness);
    gb.normalEncoded = saturate(worldNormal * 0.5 + 0.5);
    gb.emission = lighting;
    return gb;
}

//
#if !defined(PQS_SCALED_ONLY)
// Biome material: one channel's _CBL array values, with the subzone-weighted height weight already resolved for this
// pixel. The tint and brightness are read per layer by CBL_LayerGrade, and the enable and weight softness by the
// height blend, so none of them are held through the layers' sampling.
//
struct CBLBiomeMaterial
{
    uint   channel;
    float4 biome;               // per-layer detail array slice, -1 = unused
    float4 heightWeight;        // gate and height-blend weight (enable folded in)
    float4 uvScale;
    float4 uvOffset;
    float4 normalStrength;
    float4 metallicStrength;
    float4 glossStrength;
    float4 aoStrength;
    float4 distanceResampleMax;
};

// Indexed by the channel being shaded, so only that channel's values are read. Selected from four named property
// sets, the compiler held a whole set in registers across the four layers, and with the subzone blends from named
// properties it computed all four channels before the biome loop and spilled them.
CBLBiomeMaterial CBL_BiomeMaterial(uint channel, float4 subzoneMask)
{
    CBLBiomeMaterial m;
    m.channel = channel;
    m.biome = _CBLBiome[channel];
    float4 enable = _CBLEnable[channel];
    m.uvScale = _CBLUVScale[channel];
    m.uvOffset = _CBLUVOffset[channel];
    m.normalStrength = _CBLNormalStrength[channel];
    m.metallicStrength = _CBLMetallicStrength[channel];
    m.glossStrength = _CBLGlossStrength[channel];
    m.aoStrength = _CBLAOStrength[channel];
    m.distanceResampleMax = _CBLDistanceResampleMax[channel];
#if defined(SUB_ZONES_ENABLED)
    // Subzone mode replaces the height weight with a blend weighted by the subzone mask.
    [unroll]
    for (uint l = 0u; l < 4u; l++)
        m.heightWeight[l] = enable[l] * dot(_CBLSubzoneWeight[channel * 4u + l], subzoneMask);
#else
    m.heightWeight = _CBLHeightWeight[channel] * enable;
#endif
    return m;
}

// One layer's graded colour from its albedo, and its tint alpha for the height alpha. The grade is
// albedo * tint * contrast + (brightness * contrast + 0.21763764 * (1 - contrast)), then saturated about its luminance,
// with the tint and brightness blended by the subzone mask in subzone mode. PqsRender folds the contrast and the subzone
// weights into the _CBLLayerGrade arrays, so the layer blends four packed tints and adds one offset.
float3 CBL_LayerGrade(CBLBiomeMaterial mat, uint layer, float4 subzoneMask, float3 albedo, bool useColor, out float tintAlpha)
{
    uint i = mat.channel * 4u + layer;
#if defined(SUB_ZONES_ENABLED)
    tintAlpha = 1.0;
#else
    tintAlpha = _CBLTint[i].w;
#endif
    [branch]
    if (!useColor)
        return 0.0;

    float4 grade = _CBLLayerGrade[i];
#if defined(SUB_ZONES_ENABLED)
    // Subzone mode drops the tint alpha factor on the height alpha.
    float4 tint = subzoneMask.x * _CBLLayerGradeSubzoneTint[i * 4u]
                + subzoneMask.y * _CBLLayerGradeSubzoneTint[i * 4u + 1u]
                + subzoneMask.z * _CBLLayerGradeSubzoneTint[i * 4u + 2u]
                + subzoneMask.w * _CBLLayerGradeSubzoneTint[i * 4u + 3u];
#else
    float4 tint = _CBLLayerGradeTint[i];
#endif
    float3 graded = albedo * tint.rgb + (tint.w + grade.x);
    float lum = dot(graded, float3(0.2126729, 0.7151522, 0.072175));
    return grade.y * (graded - lum) + lum;
}

//
// Per-pixel inputs shared by every biome channel
//
struct CBLBiomePixel
{
    float3 triN;
    float3 triWeight;
    float3 triSign;
    bool   triNzPositive;
    float3 saBase;              // single-axis reorient terms that do not depend on the layer, see CBL_SingleAxisBase
    float3 saYDotN;
    float2 saYScale;
    float3 triPos;              // triplanar position, scaled to UVs per plane by CBL_PlaneUV
    float3 triPosDdx;
    float3 triPosDdy;
    uint   cascadeNear;         // distance-resample band indexes for CBL_LayerCascadeScale
    uint   cascadeFar;
    float  alphaToHeightFade;
    float  uvResampleOp;
    float  albedoFade;
    float  normalFade;
    float  packedFade;
    float3 prepassNormal;
    float3 geomNormalWS;
    float4 subzoneMask;
    float3 shL2;
    float3 sharedSH;
    float3 sharedSG;
    float  ambientEclipse;      // CBL_AmbientEclipse, the other bodies' eclipse that the ambient light takes
};

// One layer's normal-side results at one cascade scale. The colour and height alpha come from CBL_LayerAlbedo.
struct CBLLayerSurface
{
    float3 normal;              // triplanar space, scaled by the layer's normal strength
    float  metallic;
    float  gloss;
    float  ao;
};

// The index of this pixel's near or far cascade band for the material's channel in the band-major arrays.
uint CBL_BandIndex(CBLBiomeMaterial mat, CBLBiomePixel px, bool far)
{
    return (far ? px.cascadeFar : px.cascadeNear) * 4u + mat.channel;
}

// The layer's UV scale times its cascade scale for this pixel's near or far distance cascade. The far cascade reads its
// own copy, so the compiler loads its scales there rather than holding them from the near cascade.
float CBL_LayerCascadeScale(CBLBiomeMaterial mat, uint layer, CBLBiomePixel px, bool far)
{
    return CBL_OPAQUE(_CBLBandUVScale[CBL_BandIndex(mat, px, far)], far)[layer];
}

// A triplanar plane's layer UV and its screen derivatives: plane 0 (X) projects zy, 1 (Y) xz and 2 (Z) xy. The pixel
// keeps the position rather than each plane's UVs, which holds three values through the biome passes instead of four
// and its derivatives in six instead of eight.
void CBL_PlaneGradients(CBLBiomePixel px, uint plane, float scale, out float2 uvDdx, out float2 uvDdy)
{
    float2 triUVScale = _TriplanarUVScaleOffset.xy * 0.01;
    float2 posDdx = (plane == 0u) ? px.triPosDdx.zy : (plane == 1u) ? px.triPosDdx.xz : px.triPosDdx.xy;
    float2 posDdy = (plane == 0u) ? px.triPosDdy.zy : (plane == 1u) ? px.triPosDdy.xz : px.triPosDdy.xy;
    uvDdx = posDdx * triUVScale * scale;
    uvDdy = posDdy * triUVScale * scale;
}

CBLTileHash CBL_LayerPlaneHash(CBLBiomePixel px, uint plane, float scale, float uvOffset, float2 uvDdx, float2 uvDdy)
{
#if defined(ANTI_TILE_QUALITY_ON)
    // These arrays are square and mip all the way to 1x1. The repeat sampler cannot see an offset at that LOD.
    [branch]
    if (_PqsDetailTopMipIsOneTexel > 0.5 && max(dot(uvDdx, uvDdx), dot(uvDdy, uvDdy)) >= 1.0)
    {
        CBLTileHash top = (CBLTileHash)0;
        top.weights = float2(1.0, -1.0);
        return top;
    }
#endif
    float2 pos = (plane == 0u) ? px.triPos.zy : (plane == 1u) ? px.triPos.xz : px.triPos.xy;
    float2 uv = (pos * (_TriplanarUVScaleOffset.xy * 0.01) + _TriplanarUVScaleOffset.zw) * scale + uvOffset;
    return CBL_TileHash(uv, _StochasticScale, uvDdx, uvDdy);
}

struct CBLPlaneHashes
{
    CBLTileHash x;
    CBLTileHash y;
    CBLTileHash z;
};

CBLTileHash CBL_GetPlaneHash(CBLPlaneHashes hashes, uint plane)
{
    if (plane == 0u)
        return hashes.x;
    if (plane == 1u)
        return hashes.y;
    return hashes.z;
}

// The pixel's triplanar normal, its plane weights and its signs.
void CBL_TriplanarFrame(float3 normalOS, out float3 triN, out float3 triWeight, out float3 triSign, out bool triNzPositive)
{
    triN = normalize(mul((float3x3)TriplanarBasis, normalize(normalOS)));
    float3 triWeightRaw = pow(abs(triN), _TriplanarContrast * TriplanarContrastBoost);
    triWeight = triWeightRaw / max(triWeightRaw.x + triWeightRaw.y + triWeightRaw.z, 0.001);
    triSign = sign(triN);
    triNzPositive = triN.z >= 0.0;
}

// The single-axis reorient's terms that depend only on the pixel's normal: the X and Z plane blends on top of the
// normal, and the Y plane's dot and scale factors. Worked out once per pixel rather than in every layer.
void CBL_SingleAxisBase(float3 triN, float3 triWeight, float3 triSign, bool triNzPositive, out float3 saBase,
                        out float3 saYDotN, out float2 saYScale)
{
    float3 absN1 = abs(triN) + 1.0;
    float dotZY = triN.z + triN.y;
    float3 xBlend = triWeight.x * float3(triSign.x * dotZY, ((dotZY * triN.y) / absN1.x) - 1.0, ((dotZY * triN.z) / absN1.x) - 1.0);
    float dotXY = triN.x + triN.y;
    float3 zBlend = float3(((dotXY * triN.x) / absN1.z) - 1.0, ((dotXY * triN.y) / absN1.z) - 1.0, (triNzPositive ? 1.0 : -1.0) * dotXY);
    saBase = triN + triWeight.z * zBlend + xBlend;
    saYDotN = float3(triN.x, triN.z, absN1.y);
    saYScale = float2(triN.x, triN.z) / absN1.y;
}

// Single-axis (Y plane) triplanar layer, stock passes 4-7.
float3 CBL_ReorientSingleAxis(float4 packed, CBLBiomePixel px)
{
    float tsX = packed.w * 2.0 - 1.0;
    float tsY = packed.y * 2.0 - 1.0;
    float tsZ = sqrt(1.0 - min(tsX * tsX + tsY * tsY, 1.0));
    float yDot = dot(px.saYDotN, float3(-tsX, -tsY, tsZ));
    float3 yBlend = float3(tsX + yDot * px.saYScale.x, px.triSign.y * (yDot - tsZ), tsY + yDot * px.saYScale.y);
    return normalize(px.saBase + px.triWeight.y * yBlend);
}

// Single-axis (Y plane) layer surface, stock passes 4-7, from the layer's normal and metal texels, which
// CBL_SampleSingleAxisSurface fetches in the surface phase, only for a layer with blend weight.
CBLLayerSurface CBL_LayerSurfaceSingleAxis(CBLBiomeMaterial mat, uint layer, CBLBiomePixel px, float4 packed, float metal)
{
    float2 metSO, glossSO;
    CBL_LayerStrengths(mat.metallicStrength[layer], mat.glossStrength[layer], metSO, glossSO);
    float4 surface = _CBLLayerSurface[mat.channel * 4u + layer];

    float wy = px.triWeight.y;
    CBLLayerSurface r;
    r.normal = 0.0;
    [branch]
    if (px.normalFade > 0.0)
        r.normal = CBL_ReorientSingleAxis(packed, px) * surface.x;
#if defined(PQS_NO_METAL)
    r.metallic = 0.0;
#else
    r.metallic = (wy * metal) * metSO.x + metSO.y;
#endif
    r.gloss = (wy * packed.x) * surface.y + surface.z;
    // FLT_MIN, not 0: pow(0, 0) is exp2(0 * -inf) = NaN on AMD, and a zero AO strength must leave the layer unoccluded.
    r.ao = pow(max(wy * packed.z, FLT_MIN), surface.w);
    return r;
}

// 3-axis triplanar layer, stock passes 8-11.
float3 CBL_ReorientThreeAxis(float2 wyX, float2 wyY, float2 wyZ, float3 triN, float3 triWeight, float3 triSign, bool triNzPositive)
{
    float3 tsX, tsY, tsZ;
    tsX.xy = wyX * 2.0 - 1.0;
    tsX.z = sqrt(1.0 - min(dot(tsX.xy, tsX.xy), 1.0));
    tsY.xy = wyY * 2.0 - 1.0;
    tsY.z = sqrt(1.0 - min(dot(tsY.xy, tsY.xy), 1.0));
    tsZ.xy = wyZ * 2.0 - 1.0;
    tsZ.z = sqrt(1.0 - min(dot(tsZ.xy, tsZ.xy), 1.0));

    float3 absN = abs(triN) + 1.0;
    float xDot = dot(float3(triN.z, triN.y, absN.x), float3(-tsX.x, -tsX.y, tsX.z));
    float yDot = dot(float3(triN.x, triN.z, absN.y), float3(-tsY.x, -tsY.y, tsY.z));
    float zDot = dot(float3(triN.x, triN.y, absN.z), float3(-tsZ.x, -tsZ.y, tsZ.z));
    float zSign = triNzPositive ? 1.0 : -1.0;

    float3 blended;
    blended.x = triN.x + triWeight.z * (tsZ.x + (zDot * triN.x / absN.z)) + triWeight.x * triSign.x * (-tsX.z + xDot) + triWeight.y * (tsY.x + (yDot * triN.x / absN.y));
    blended.y = triN.y + triWeight.z * (tsZ.y + (zDot * triN.y / absN.z)) + triWeight.x * (tsX.y + (xDot * triN.y / absN.x)) + triWeight.y * (triSign.y * (-tsY.z + yDot));
    blended.z = triN.z + triWeight.z * zSign * (-tsZ.z + zDot) + triWeight.x * (tsX.x + (xDot * triN.z / absN.x)) + triWeight.y * (tsY.y + (yDot * triN.z / absN.y));
    return normalize(blended);
}

// 3-axis layer surface, stock passes 8-11.
CBLLayerSurface CBL_LayerSurfaceThreeAxis(CBLBiomeMaterial mat, uint layer, CBLBiomePixel px, float layerScale,
                                         bool reuseHash, CBLPlaneHashes hashes)
{
    float index = mat.biome[layer];
    float2 metSO, glossSO;
    CBL_LayerStrengths(mat.metallicStrength[layer], mat.glossStrength[layer], metSO, glossSO);
    // A zero metallic scale multiplies the metal texels away, so the layer skips their fetches.
    bool sampleMetal = px.packedFade > 0.0 && metSO.x != 0.0;

    float nrmX = 0, nrmZ = 0, met = 0;
    float2 wy[3];
    [unroll]
    for (uint p = 0u; p < 3u; p++)
    {
        wy[p] = 0.0;
        float w = px.triWeight[p];
        [branch]
        if (w > 0.001)
        {
            float2 uvDdx, uvDdy;
            CBL_PlaneGradients(px, p, layerScale, uvDdx, uvDdy);
            CBLTileHash hash = CBL_GetPlaneHash(hashes, p);
            [branch]
            if (!reuseHash)
                hash = CBL_LayerPlaneHash(px, p, layerScale, mat.uvOffset[layer], uvDdx, uvDdy);
            float4 nrm = CBL_SamplePreparedDetail(TEXTURE2D_ARRAY_ARGS(_SmallNormalArray, sampler_LinearRepeat), hash, index, uvDdx, uvDdy);
            float m = 0.0;
#if !defined(PQS_NO_METAL)
            [branch]
            if (sampleMetal)
                m = CBL_SamplePreparedDetail(TEXTURE2D_ARRAY_ARGS(_SmallMetalArray, sampler_LinearRepeat), hash, index, uvDdx, uvDdy).x;
#endif
            nrmX += w * nrm.x;
            nrmZ += w * nrm.z;
            met += w * m;
            wy[p] = float2(nrm.w, nrm.y);
        }
    }

    CBLLayerSurface r;
    float4 surface = _CBLLayerSurface[mat.channel * 4u + layer];
    r.normal = 0.0;
    [branch]
    if (px.normalFade > 0.0)
        r.normal = CBL_ReorientThreeAxis(wy[0], wy[1], wy[2], px.triN, px.triWeight, px.triSign, px.triNzPositive) * surface.x;
#if defined(PQS_NO_METAL)
    r.metallic = 0.0;
#else
    r.metallic = met * metSO.x + metSO.y;
#endif
    r.gloss = nrmX * surface.y + surface.z;
    // FLT_MIN, not 0: pow(0, 0) is exp2(0 * -inf) = NaN on AMD, and a zero AO strength must leave the layer unoccluded.
    r.ao = pow(max(nrmZ, FLT_MIN), surface.w);
    return r;
}

// A single-axis layer's normal and metal texels, fetched with its albedo from the same tile hash and UV.
void CBL_SampleSingleAxisSurface(CBLBiomeMaterial mat, uint layer, CBLBiomePixel px, CBLTileHash hash,
                                 float2 uvDdx, float2 uvDdy, out float4 packed, out float metal)
{
    float index = mat.biome[layer];
    // The normal map also stores gloss and AO, so either fade can require the fetch.
    packed = 0.0;
    [branch]
    if (px.normalFade > 0.0 || px.packedFade > 0.0)
        packed = CBL_SamplePreparedDetail(TEXTURE2D_ARRAY_ARGS(_SmallNormalArray, sampler_LinearRepeat), hash, index, uvDdx, uvDdy);
    metal = 0.0;
#if !defined(PQS_NO_METAL)
    // A zero metallic scale multiplies the metal texel away, so the layer skips its fetch.
    float2 metSO, glossSO;
    CBL_LayerStrengths(mat.metallicStrength[layer], mat.glossStrength[layer], metSO, glossSO);
    [branch]
    if (px.packedFade > 0.0 && metSO.x != 0.0)
        metal = CBL_SamplePreparedDetail(TEXTURE2D_ARRAY_ARGS(_SmallMetalArray, sampler_LinearRepeat), hash, index, uvDdx, uvDdy).x;
#endif
}

// One layer's graded colour (xyz) and height alpha (w). Keep the sampled plane hashes for the surface phase.
// Gradients are cheap to reconstruct there, and need not be held across the height blend.
float4 CBL_LayerAlbedo(CBLBiomeMaterial mat, uint layer, bool threeAxis, CBLBiomePixel px, float layerScale,
                       bool sharedHash, CBLPlaneHashes sharedPlanes, out CBLPlaneHashes hashes)
{
    float index = mat.biome[layer];
    float3 albRGB = 0;
    float albA = 0;
    hashes = (CBLPlaneHashes)0;
    [unroll]
    for (uint p = 0u; p < 3u; p++)
    {
        float w = px.triWeight[p];
        [branch]
        if (threeAxis ? w > 0.001 : p == 1u)
        {
            float2 uvDdx, uvDdy;
            CBL_PlaneGradients(px, p, layerScale, uvDdx, uvDdy);
            CBLTileHash hash = CBL_GetPlaneHash(sharedPlanes, p);
            [branch]
            if (!sharedHash)
                hash = CBL_LayerPlaneHash(px, p, layerScale, mat.uvOffset[layer], uvDdx, uvDdy);
            if (p == 0u)
                hashes.x = hash;
            else if (p == 1u)
                hashes.y = hash;
            else
                hashes.z = hash;
            float4 alb = CBL_SamplePreparedDetail(TEXTURE2D_ARRAY_ARGS(_SmallAlbedoArray, sampler_LinearRepeat), hash, index, uvDdx, uvDdy);
            // The colour is read only with a visible albedo, CBL_LayerGrade returns zero otherwise.
            [branch]
            if (px.albedoFade > 0.0)
                albRGB += w * alb.xyz;
            albA += w * alb.w;
        }
    }

    float tintAlpha;
    float3 graded = CBL_LayerGrade(mat, layer, px.subzoneMask, albRGB, px.albedoFade > 0.0, tintAlpha);
    return float4(graded, albA * tintAlpha);
}

// The cascades' blended layer results, summed with their distance-resample lerp weights.
struct CBLCascadeSum
{
    float3 color;
    float3 normal;
    float  gloss;
    float  ao;
    float  metallic;
};

// Samples the active layers at one cascade scale, height-blends them, and adds the blend weighted by cascadeWeight.
//
// The blend weights depend only on each layer's height alpha, which comes from its albedo. So the albedo of all four
// layers is fetched first, keeping each layer's colour and height alpha, and then each layer's normal and metal are
// fetched and added straight into the sums with its weight. Fetched together, each layer's ten results were held until
// the blend, about thirty registers through the last layer's sampling. Each texture is still fetched once.
//
// Fetch surface texels only for a layer with blend weight. Reuse the albedo hashes, including the choice of one tap or two.
void CBL_AccumulateCascade(CBLBiomeMaterial mat, bool threeAxis, bool active[4], bool far, float4 layerWeight,
                           CBLBiomePixel px, float cascadeWeight, inout CBLCascadeSum sum)
{
    float4 heightWeight = mat.heightWeight;

    // Unrolled so albedo[] and the per-layer uniforms index statically. As a dynamic loop FXC kept the layer results
    // in an indexable temp array.
    float4 albedo[4];
    CBLPlaneHashes hashes[4];
    float4 canShare = _CBLBandSharedHash[CBL_BandIndex(mat, px, far)];

    // Height blend inputs. The far cascade computes its own from copies of the layer weight and softness. Otherwise the
    // compiler kept the near cascade's results, about a dozen registers, through every far fetch. A layer with no
    // enabled weight cannot change the height blend, so its albedo is fetched only if the colour sum needs it.
    float4 lw = CBL_OPAQUE(layerWeight, far);
    float4 enabledWeight = lw * _CBLEnable[mat.channel];
    float4 blendInput = lw * heightWeight;
    float4 normalizedBlend = blendInput / max(dot(blendInput, 1.0), 0.001);
    float4 soft = max(CBL_OPAQUE(_CBLWeightSoftness[mat.channel], far), 0.001);

    bool fetched[4] = { false, false, false, false };
    [unroll]
    for (uint k = 0u; k < 4u; k++)
    {
        albedo[k] = 0.0;
        hashes[k] = (CBLPlaneHashes)0;
        [branch]
        if (active[k] && enabledWeight[k] > 0.0)
        {
            // An equal scale and UV offset give the same hash on every sampled plane.
            bool sharedHash = k > 0u && fetched[0] && canShare[k] > 0.5;
            float scale = CBL_LayerCascadeScale(mat, k, px, far);
            albedo[k] = CBL_LayerAlbedo(mat, k, threeAxis, px, scale, sharedHash, hashes[0], hashes[k]);
            fetched[k] = true;
        }
    }

    float4 heightAlpha = float4(albedo[0].w, albedo[1].w, albedo[2].w, albedo[3].w);
    float4 heightBlend = saturate(pow(max(heightAlpha * enabledWeight + heightWeight - 0.5, 0.0), soft) - 0.5);
    float4 hb = heightWeight * heightBlend;
    float threshold = _HeightblendFactor.x - max(max(hb.x, hb.y), max(hb.z, hb.w));
    float4 blend = max(heightBlend * heightWeight + threshold, 0.0);
    float4 w = blend / max(dot(blend, 1.0), 0.001);

    // Alpha-to-height fade between the height blend and the plain weight blend.
    // Every layer colour is zero with no visible albedo, so the sum stays zero.
    [branch]
    if (px.albedoFade > 0.0)
    {
        float3 blendedColor = 0, normalizedColor = 0;
        [unroll]
        for (uint j = 0u; j < 4u; j++)
        {
            // A layer skipped above still counts when the colour blend gives it weight.
            [branch]
            if (active[j] && !fetched[j] && (w[j] > 0.0 || normalizedBlend[j] > 0.0))
            {
                bool sharedHash = j > 0u && fetched[0] && canShare[j] > 0.5;
                float scale = CBL_LayerCascadeScale(mat, j, px, far);
                albedo[j] = CBL_LayerAlbedo(mat, j, threeAxis, px, scale, sharedHash, hashes[0], hashes[j]);
                fetched[j] = true;
            }
            blendedColor += albedo[j].xyz * w[j];
            normalizedColor += albedo[j].xyz * normalizedBlend[j];
        }
        sum.color += cascadeWeight * lerp(blendedColor, normalizedColor, px.alphaToHeightFade);
    }

    // An inactive layer's surface values are zero, so it adds nothing.
    [unroll]
    for (uint s = 0u; s < 4u; s++)
    {
        [branch]
        if (active[s] && (px.normalFade > 0.0 || px.packedFade > 0.0) && w[s] > 0.0)
        {
            float layerScale = CBL_LayerCascadeScale(mat, s, px, far);
            bool sharedHash = !fetched[s] && s > 0u && fetched[0] && canShare[s] > 0.5;
            CBLPlaneHashes prepared = hashes[s];
            if (sharedHash)
                prepared = hashes[0];
            bool reuseHash = fetched[s] || sharedHash;
            CBLLayerSurface r;
            if (threeAxis)
                r = CBL_LayerSurfaceThreeAxis(mat, s, px, layerScale, reuseHash, prepared);
            else
            {
                float2 uvDdx, uvDdy;
                CBL_PlaneGradients(px, 1u, layerScale, uvDdx, uvDdy);
                CBLTileHash hash = prepared.y;
                [branch]
                if (!reuseHash)
                    hash = CBL_LayerPlaneHash(px, 1u, layerScale, mat.uvOffset[s], uvDdx, uvDdy);
                float4 yNormal;
                float yMetal;
                CBL_SampleSingleAxisSurface(mat, s, px, hash, uvDdx, uvDdy, yNormal, yMetal);
                r = CBL_LayerSurfaceSingleAxis(mat, s, px, yNormal, yMetal);
            }
            float ws = cascadeWeight * w[s];
            sum.normal += ws * r.normal;
            sum.gloss += ws * r.gloss;
            sum.ao += ws * r.ao;
            sum.metallic += ws * r.metallic;
        }
    }
}

// One biome channel's additive contribution (one stock additive pass), blended into gb.
//
// Inside a distance-resample transition the layers are sampled at two cascade scales, height-blended separately, and
// lerped by uvResampleOp. The cascades run one after the other and each one's blended result is accumulated with its
// lerp weight, so only one cascade's layer colours are held at a time. Holding both until a single blend kept
// about sixty registers live through every layer's sampling. Outside a transition, which is most terrain, both
// cascades use the same scale and the near cascade alone, weighted 1, gives the same result.
//
void CBL_AccumulateBiome(uint channel, bool threeAxis, float4 layerWeight, float projRatio, CBLBiomePixel px,
                         inout CBLGBuffer gb)
{
    CBLBiomeMaterial mat = CBL_BiomeMaterial(channel, px.subzoneMask);
    bool biomeActive = projRatio > 0.0;

    // The cascades differ for a layer when its tier reaches past the far band, since both band indexes clamp to the
    // tier. Compared by band rather than by scale, so no scale is computed here and held into the cascades.
    bool active[4];
#if defined(PQS_CASCADE_4)
    // Redux: every pixel is past the last resample band, so both cascades are band 4 and the near one alone counts.
    [unroll]
    for (uint l = 0u; l < 4u; l++)
        active[l] = mat.biome[l] >= 0.0 && biomeActive && mat.heightWeight[l] > 0.0;

    CBLCascadeSum sum = (CBLCascadeSum)0;
    CBL_AccumulateCascade(mat, threeAxis, active, false, layerWeight, px, 1.0, sum);
#else
    bool cascadesDiffer = false;
    [unroll]
    for (uint l = 0u; l < 4u; l++)
    {
        active[l] = mat.biome[l] >= 0.0 && biomeActive && mat.heightWeight[l] > 0.0;
        cascadesDiffer = cascadesDiffer || (active[l] && _CBLBandBeyondTier[px.cascadeFar * 4u + channel][l] > 0.5);
    }
    cascadesDiffer = cascadesDiffer && px.cascadeNear != px.cascadeFar;

    // Keep near and far in the same sampling code, in the original accumulation order.
    CBLCascadeSum sum = (CBLCascadeSum)0;
    uint count = cascadesDiffer ? 2u : 1u;
    float nearWeight = cascadesDiffer ? px.uvResampleOp : 1.0;
    [loop]
    for (uint cascade = 0u; cascade < count; ++cascade)
    {
        bool far = cascade != 0u;
        CBL_AccumulateCascade(mat, threeAxis, active, far, layerWeight, px, far ? 1.0 - nearWeight : nearWeight, sum);
    }
#endif
    float3 color = sum.color, normal = sum.normal;
    float gloss = sum.gloss, ao = sum.ao, metallic = sum.metallic;

    float3 finalColor = projRatio * color;
    // The layer normals are summed in triplanar space and taken to world space once, rather than once per layer.
    float3 blendedNormal = projRatio * mul((float3x3)TriplanarToWorld, normal);

    // Shortest-arc rotation from the geometric normal to the blended layer normal, applied to the prepass normal.
    float3 finalNormal = px.prepassNormal;
    [branch]
    if (px.normalFade > 0.0)
    {
        float3 rotated = CBL_RotateByHalfArcQuat(px.geomNormalWS, blendedNormal, px.prepassNormal);
        finalNormal = lerp(px.prepassNormal, rotated, px.normalFade);
    }

    float finalSmoothness = projRatio * gloss * px.packedFade;
    float finalOcclusion = projRatio * ao * px.packedFade;
    float finalMetallic = projRatio * metallic * px.packedFade;

    float3 albedoOut = finalColor * px.albedoFade;
    float3 diffuseOut = (0.96 - 0.96 * finalMetallic) * albedoOut;
    // Ambient is evaluated at each pass's own normal, then weighted by its raw albedo and occlusion.
    // The final G-buffer values are clamped and include metallic attenuation, so they cannot reproduce this.
    [branch]
    if (px.albedoFade > 0.0)
    {
        float3 shLight = px.sharedSH;
        float3 atmosSpec = px.sharedSG;
        [branch]
        if (px.normalFade > 0.0)
        {
            shLight = CBL_AmbientSH(finalNormal, px.shL2);
            atmosSpec = KSP2_SphericalGaussianAmbient(finalNormal);
        }
        float occlusionTerm = finalOcclusion + (1.0 - projRatio) * finalOcclusion;
        gb.emission += (shLight * occlusionTerm + atmosSpec) * albedoOut * px.ambientEclipse;
    }

    // The stock blend state, with the UNORM targets clamping each step.
    float alpha = saturate(projRatio);
    gb.diffuse = saturate(gb.diffuse + saturate(diffuseOut));
    gb.occlusion = saturate(gb.occlusion + saturate(finalOcclusion));
    gb.smoothness = saturate(gb.smoothness + saturate(finalSmoothness));
    gb.normalEncoded = saturate(saturate(finalNormal * 0.5 + 0.5) * alpha + gb.normalEncoded * (1.0 - alpha));
}

// One additive biome pass, run when the triangle is in its zone and bucket and touches its biome channel: the pass's
// layer weights from the prepass, then its channel's layers blended into gb. Passes 0-3 are flat R G B A
// (single-axis), 4-7 non-flat R G B A (3-axis).
void CBL_BiomePass(uint passIndex, bool threeAxis, uint triangleFlags, float3 screenPos, float4 biomeMask,
                   float projSum, CBLBiomePixel px, inout CBLGBuffer gb)
{
    uint channel = passIndex & 3u;
    uint bucketBit = threeAxis ? CBL_BUCKET_NON_FLAT : CBL_BUCKET_FLAT;
    // The pass test and the prepass UV are worked out in each pass from the triangle's flags and the screen position,
    // read again from the interpolants. Worked out once before the loops, they were spilled and every pass waited on
    // reloading them.
    uint flags = triangleFlags | (uint)CBL_OPAQUE(0.0, passIndex);
    uint biomeBits = ((flags & CBL_ZONE_MASK) != 0u) ? (flags & CBL_DebugBiomeMask() & CBL_BIOME_BITS) : 0u;
    [branch]
    if ((biomeBits & (1u << channel)) != 0u && (flags & CBL_DebugTriplanarBucketing() & bucketBit) != 0u)
    {
        float projRatio = biomeMask[channel] / projSum;
        [branch]
        if (projRatio == 0.0)
            return;

        // Keyed to the pass, so each pass fetches its own weights in its branch rather than all four before the loop.
        float3 passScreenPos = CBL_OPAQUE(screenPos, passIndex);
        float2 passPrepassUV = passScreenPos.xy / passScreenPos.z;
        float4 layerWeight;
        [branch]
        if (channel == 0u)
            layerWeight = SAMPLE_TEXTURE2D_LOD(_LocalSpacePrepassTex0, sampler_PointClamp, passPrepassUV, 0);
        else if (channel == 1u)
            layerWeight = SAMPLE_TEXTURE2D_LOD(_LocalSpacePrepassTex1, sampler_PointClamp, passPrepassUV, 0);
        else if (channel == 2u)
            layerWeight = SAMPLE_TEXTURE2D_LOD(_LocalSpacePrepassTex2, sampler_PointClamp, passPrepassUV, 0);
        else
            layerWeight = SAMPLE_TEXTURE2D_LOD(_LocalSpacePrepassTex3, sampler_PointClamp, passPrepassUV, 0);
        CBL_AccumulateBiome(channel, threeAxis, layerWeight, projRatio, px, gb);
    }
}
#endif

//
// Fragment
//
float _PqsPackedPrepassNormal;
float _PqsPrepassDistanceState;

KSP2Surface CBL_Surface(CBLForwardVaryings i, out float3 normalWS, out float3 viewDirWS, out float ambientEclipse)
{
    CBL_DitherAlphaTest(i.positionCS.xy);

    // The base ambient term depends on the R channel's share even with no biome detail.
    float4 biomeMask = SAMPLE_TEXTURE2D(_BiomeMaskTex, sampler_LinearRepeat, i.uv.xy);

    // DEBUG_OUTPUT_BIOME_COLOR is a dynamic branch, uniform over the draw, not a variant.
    [branch]
    if (DEBUG_OUTPUT_BIOME_COLOR)
    {
        // Unlit biome mask view: R red, G green, B blue, A yellow.
        float4 maskNorm = biomeMask / max(dot(biomeMask, 1.0), 0.001);
        float3 debugColor = maskNorm.x * float3(1.0, 0.0, 0.0) + maskNorm.y * float3(0.0, 1.0, 0.0)
                          + maskNorm.z * float3(0.0, 0.0, 1.0) + maskNorm.w * float3(1.0, 1.0, 0.0);
        normalWS = normalize(i.normalWS);
        viewDirWS = GetWorldSpaceNormalizeViewDir(i.positionWS);
        ambientEclipse = 1.0;
        KSP2Surface debugSurface = (KSP2Surface)0;
        debugSurface.emission = debugColor;
        debugSurface.alpha = 1.0;
        return debugSurface;
    }

    float3 positionWS = i.positionWS;
    float cameraDist = distance(_WorldSpaceCameraPos, positionWS);
    ambientEclipse = CBL_AmbientEclipse(i);
    float2 resampleOp;
    float baseNormalFade;
    float3 baseSH, baseSG;
#if defined(PQS_SCALED_ONLY)
    float3 ts = CBL_DecodeDxt5nm(SAMPLE_TEXTURE2D(_NormalScaledTex, sampler_LinearRepeat, i.uv.xy));
    float3 scaledNormal = normalize(i.tangentWS * ts.x + i.bitangentWS * ts.y + i.normalWS * ts.z);
    // Match target 4's quantization when a scaled-only draw bypasses the prepass.
    float3 prepassNormal = _PqsPackedPrepassNormal > 0.5
        ? round(saturate(scaledNormal * 0.5 + 0.5) * 1023.0) * (2.0 / 1023.0) - 1.0
        : f16tof32(f32tof16(scaledNormal));
    CBLGBuffer gb = CBL_BasePass(i, prepassNormal, cameraDist, 0.0, biomeMask, ambientEclipse, resampleOp,
        baseNormalFade, baseSH, baseSG);
#else
    // Unlike the scaled-only variant, the full pass can have a mid, large or decal normal with no biome detail.
    // The prepass normal is still needed for base ambient, lighting and the G-buffer in that case.
    float2 prepassUV = i.screenPos.xy / i.screenPos.z;
    float3 localPos = mul(_PQSToLocal, float4(positionWS, 1.0)).xyz;
    uint flags = i.triangleInfo.x;
    float4 prepassSample = SAMPLE_TEXTURE2D_LOD(_LocalSpacePrepassTex4, sampler_PointClamp, prepassUV, 0);
    float3 prepassNormal = prepassSample.xyz;
    // Keep length here: both biome blending and ambient use the stored vector before final normalization.
    if (_PqsPackedPrepassNormal > 0.5)
        prepassNormal = prepassSample.w > 0.0 ? prepassNormal * 2.0 - 1.0 : 0.0;
    CBLGBuffer gb = CBL_BasePass(i, prepassNormal, cameraDist, localPos, biomeMask, ambientEclipse, resampleOp,
        baseNormalFade, baseSH, baseSG);

    // Per-pixel biome inputs. The triplanar position comes from the world position through one combined matrix, as
    // stock's compiled shader took it. Through the PQS-space position first, every pixel was rounded at the body's
    // radius, 3 cm on Laythe and 6 cm on Kerbin, and the detail textures, tiled every metre or so, showed those steps as
    // blocks up close. The combined translation is rounded once for all pixels and the per-pixel terms stay small. The
    // height axis is measured from the body's radius, so the side projections on cliffs keep that precision too.
    CBLBiomePixel px = (CBLBiomePixel)0;
    // Triplanar gradients are only optional under the draw-wide distance proof, not at a per-pixel fade boundary.
    [branch]
    if (_PqsPrepassDistanceState < 2.0)
    {
        float4x4 worldToTriplanar;
        [branch]
        if (_PqsWorldToTriplanar[3][3] > 0.5)
            worldToTriplanar = _PqsWorldToTriplanar;
        else
            worldToTriplanar = mul(TriplanarBasis, _PQSToLocal);
        worldToTriplanar._m13 -= SphereRadius;
        float3 triplanarLocalPos = mul(worldToTriplanar, float4(positionWS, 1.0)).xyz;
        px.triPos = triplanarLocalPos;
        px.triPosDdx = ddx(triplanarLocalPos);
        px.triPosDdy = ddy(triplanarLocalPos);
#if defined(SUB_ZONES_ENABLED)
        px.subzoneMask = SAMPLE_TEXTURE2D(_SubzoneMaskTex, sampler_LinearRepeat, i.uv.xy);
#endif
    }
    px.albedoFade = resampleOp.x * (1.0 - CBL_RampFade(cameraDist, _AlbedoScaledFadeParams));
    px.normalFade = baseNormalFade;
    px.packedFade = resampleOp.y * (1.0 - CBL_RampFade(cameraDist, _PackedScaledFadeParams));
    // Albedo alpha still drives the layer blend when the colour is faded but normal or packed survive.
    px.albedoFade = 0.001 < px.albedoFade ? px.albedoFade : 0.0;
    px.normalFade = 0.001 < px.normalFade ? px.normalFade : 0.0;
    px.packedFade = 0.001 < px.packedFade ? px.packedFade : 0.0;
    uint biomeBits = ((flags & CBL_ZONE_MASK) != 0u) ? (flags & CBL_DebugBiomeMask() & CBL_BIOME_BITS) : 0u;
    uint bucket = flags & CBL_DebugTriplanarBucketing();
    bool hasDetail = max(px.albedoFade, max(px.normalFade, px.packedFade)) > 0.0;
    bool hasFlat = (bucket & CBL_BUCKET_FLAT) != 0u && biomeBits != 0u;
    bool hasNonFlat = (bucket & CBL_BUCKET_NON_FLAT) != 0u && biomeBits != 0u;
    float projSum = max(dot(biomeMask, 1.0), 0.001);
    // With no biome detail, the old passes only blended the same prepass normal repeatedly. The base already
    // holds that normal unless its unthresholded fade is nonzero. In that narrow band, compose the lerp weights.
    [branch]
    if (!hasDetail && baseNormalFade != 0.0 && (hasFlat || hasNonFlat))
    {
        float4 alpha = saturate(biomeMask / projSum);
        float4 keep = 1.0 - alpha * float4((biomeBits & 1u) != 0u, (biomeBits & 2u) != 0u,
                                            (biomeBits & 4u) != 0u, (biomeBits & 8u) != 0u);
        float retainBase = keep.x * keep.y * keep.z * keep.w;
        if (hasFlat && hasNonFlat)
            retainBase *= retainBase;
        gb.normalEncoded = lerp(saturate(prepassNormal * 0.5 + 0.5), gb.normalEncoded, retainBase);
    }
    [branch]
    if (hasDetail && (hasFlat || hasNonFlat))
    {
        px.alphaToHeightFade = CBL_RampFade(cameraDist, _AlphaToHeightFadeParams);
        px.uvResampleOp = 1.0;
#if defined(PQS_CASCADE_4)
        px.cascadeNear = 4u;
        px.cascadeFar = 4u;
#else
        float normalizedDist = min(cameraDist * 2.0e-05, 1.0);
        float4 cascadeT = (normalizedDist - _DistanceResampleFadeRangesNeg) / (_DistanceResampleFadeRangesPos - _DistanceResampleFadeRangesNeg);
        CBL_CascadeBand(cascadeT, px.cascadeNear, px.cascadeFar);
        [unroll]
        for (int k = 0; k < 4; k++)
        {
            if (cascadeT[k] > 0.001)
                px.uvResampleOp = saturate(cascadeT[k]);
        }
#endif
        CBL_TriplanarFrame(i.normalOS, px.triN, px.triWeight, px.triSign, px.triNzPositive);
        // Only the single-axis passes read this, and they run only for a flat triangle with a biome bit.
        [branch]
        if ((bucket & CBL_BUCKET_FLAT) != 0u && biomeBits != 0u)
            CBL_SingleAxisBase(px.triN, px.triWeight, px.triSign, px.triNzPositive, px.saBase, px.saYDotN, px.saYScale);
    }
    px.prepassNormal = prepassNormal;
    px.geomNormalWS = i.normalWS;
    px.ambientEclipse = ambientEclipse;
    px.shL2 = i.shL2;
    px.sharedSH = baseSH;
    px.sharedSG = baseSG;
    // At zero normal detail every biome uses the prepass normal. The base normally does too, except while
    // its unthresholded fade is between zero and the biome cutoff.
    [branch]
    if (hasDetail && px.albedoFade > 0.0 && px.normalFade == 0.0 && baseNormalFade != 0.0)
    {
        px.sharedSH = CBL_AmbientSH(prepassNormal, i.shL2);
        px.sharedSG = KSP2_SphericalGaussianAmbient(prepassNormal);
    }

    // Additive biome passes in stock pass order, the single-axis passes 0-3 and then the 3-axis passes 4-7. Each mode
    // has its own loop, so the compiler allocates registers for each apart: the single-axis passes need fewer, and in
    // one loop they took on the 3-axis code's spills. Each mode's code is also laid out in one piece. Branching on the
    // mode inside every layer interleaved the two modes' code, and warps stalled more on instruction fetch.
    [branch]
    if (hasDetail && hasFlat)
    {
        [loop]
        for (uint flatPass = 0u; flatPass < 4u; flatPass++)
            CBL_BiomePass(flatPass, false, i.triangleInfo.x, i.screenPos.xyz, biomeMask, projSum, px, gb);
    }
    // The 3-axis passes work the triplanar frame out again from a copy of the normal, so the single-axis loop does not
    // hold it. It needs only the Y weight and sign, and its own terms from CBL_SingleAxisBase. A pixel with no 3-axis
    // pass skips the frame and the loop.
    [branch]
    if (hasDetail && hasNonFlat)
    {
        CBL_TriplanarFrame(CBL_OPAQUE(i.normalOS, 1u), px.triN, px.triWeight, px.triSign, px.triNzPositive);
        [loop]
        for (uint nonFlatPass = 4u; nonFlatPass < 8u; nonFlatPass++)
            CBL_BiomePass(nonFlatPass, true, i.triangleInfo.x, i.screenPos.xyz, biomeMask, projSum, px, gb);
    }
#endif

    // Light the accumulated GBuffer: direct lights + reflection specular + RT3 (ambient, emission).
    normalWS = normalize(gb.normalEncoded * 2.0 - 1.0);
    viewDirWS = GetWorldSpaceNormalizeViewDir(positionWS);
    float specularStrength = max(max(gb.specular.r, gb.specular.g), gb.specular.b);

    KSP2Surface surface;
    surface.albedo = gb.diffuse;
    surface.diffuseAlbedo = gb.diffuse;
    surface.F0 = gb.specular;
    surface.metallic = (specularStrength - 0.04) / 0.96;    // gives oneMinusReflectivity = 1 - max(F0), as the deferred reflections did
    surface.smoothness = gb.smoothness;
    surface.occlusion = gb.occlusion;
    surface.emission = gb.emission;
    surface.alpha = 1.0;

    return surface;
}

float3 CBL_IndirectAndEmission(CBLForwardVaryings i, float3 normalWS, float3 viewDirWS, KSP2Surface surface,
                               float ambientEclipse)
{
    [branch]
    if (DEBUG_OUTPUT_BIOME_COLOR)
        return surface.emission;
    // The base and biome passes already accumulated diffuse ambient into emission.
    [branch]
    if (_ReflectionIntensityMultiplier == 0.0 || surface.occlusion == 0.0 || ambientEclipse == 0.0)
        return surface.emission;

    float3 weight = KSP2_EnvironmentReflectionWeight(normalWS, viewDirWS, surface.smoothness,
        0.96 - surface.metallic * 0.96, surface.F0, surface.occlusion);
    [branch]
    if (all(weight == 0.0))
        return surface.emission;

    float3 reflected = KSP2_EnvironmentReflection(reflect(-viewDirWS, normalWS), i.positionWS, surface.smoothness,
        GetNormalizedScreenSpaceUV(i.positionCS));
    return (reflected * weight) * ambientEclipse + surface.emission;
}

half4 CBL_ForwardFragment(CBLForwardVaryings i) : SV_Target
{
    float3 normalWS, viewDirWS;
    float ambientEclipse;
    KSP2Surface surface = CBL_Surface(i, normalWS, viewDirWS, ambientEclipse);
    [branch]
    if (DEBUG_OUTPUT_BIOME_COLOR)
        return half4(CBL_IndirectAndEmission(i, normalWS, viewDirWS, surface, ambientEclipse), 1.0);
    float2 urpScreenUV = GetNormalizedScreenSpaceUV(i.positionCS);
    float3 direct = KSP2_DirectLighting(i.positionWS, i.positionCS, normalWS, viewDirWS, surface, urpScreenUV);
    return half4(direct + CBL_IndirectAndEmission(i, normalWS, viewDirWS, surface, ambientEclipse), 1.0);
}

#if defined(KSP2_GBUFFER_PASS)
// The terrain's environment specular is KSP2_IndirectLighting's, so the screen-space reflections may replace it.
GBufferFragOutput CBL_GBufferFragment(CBLForwardVaryings i)
{
    float3 normalWS, viewDirWS;
    float ambientEclipse;
    KSP2Surface surface = CBL_Surface(i, normalWS, viewDirWS, ambientEclipse);
    return KSP2_GBufferOutputWithIndirect(surface, i.positionCS, normalWS,
        CBL_IndirectAndEmission(i, normalWS, viewDirWS, surface, ambientEclipse), kKSP2MaterialFlagEnvironmentReflections);
}
#endif

#endif // KSP2_CELESTIALBODY_LOCAL_FORWARD_INCLUDED
