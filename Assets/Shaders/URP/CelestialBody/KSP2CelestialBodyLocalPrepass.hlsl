// KSP2CelestialBodyLocalPrepass.hlsl
//
// Local-space prepass of CelestialBody_Local (stock passes 13-15, here 5-7). PqsRender
// draws into graph-owned weights and normals, which the surface draw reads back
// as _LocalSpacePrepassTex0..4 at screen UV:
//   SV_Target0..3  per-layer height/slope weights of biome R, G, B, A (LAYERS4)
//   SV_Target4     blended world normal (scaled normal, then subzone, Mid and Large layers, then decals)
// The pass defines CBL_PREPASS_ZONE (zone bit) and one of CBL_DECALS_NONE / CBL_DECALS_PACKED4 /
// CBL_DECALS_INFINITE before including this file. Math from the Redux port Prepass.cginc and Decals.cginc.

#ifndef KSP2_CELESTIALBODY_LOCAL_PREPASS_INCLUDED
#define KSP2_CELESTIALBODY_LOCAL_PREPASS_INCLUDED

struct CBLPrepassVaryings
{
    float4 positionCS   : SV_POSITION;
    float  clipDist     : SV_ClipDistance0;
    float3 uvHeight     : TEXCOORD0;    // xy planet UV, z terrain height
    float3 positionWS   : TEXCOORD1;
    float3 tangentWS    : TEXCOORD2;
    float3 bitangentWS  : TEXCOORD3;
    float3 normalWS     : TEXCOORD4;
    float3 normalOS     : TEXCOORD5;
#if defined(CBL_DECALS_PACKED4)
    nointerpolation uint triangleData : TEXCOORD6;
#endif
};

struct CBLPrepassOutput
{
    float4 tex0   : SV_Target0;
    float4 tex1   : SV_Target1;
    float4 tex2   : SV_Target2;
    float4 tex3   : SV_Target3;
    float4 normal : SV_Target4;
};

#if defined(CBL_DECALS_PACKED4) || defined(CBL_DECALS_INFINITE)
StructuredBuffer<uint> _PqsDecalRangeBaseVertices;
#endif

CBLPrepassVaryings CBL_PrepassVertex(uint vertexID : SV_VertexID)
{
#if defined(CBL_DECALS_PACKED4)
    vertexID += _PqsDecalRangeBaseVertices[1u];
#elif defined(CBL_DECALS_INFINITE)
    vertexID += _PqsDecalRangeBaseVertices[2u];
#endif
    uint flags = CBL_TriangleFlags(vertexID);
    CBLPrepassVaryings o;
    o.clipDist = CBL_ClipDistance(flags, CBL_PREPASS_ZONE);
    // Redux: a clipped quad skips the mesh fetch, the frame and the transform. A NaN position culls the triangle.
    [branch]
    if (o.clipDist < 0.0)
    {
        o = (CBLPrepassVaryings)0;
        o.positionCS = asfloat(0x7FC00000u);
        o.clipDist = -1.0;
#if defined(CBL_DECALS_PACKED4)
        o.triangleData = 0u;
#endif
        return o;
    }
    QuadMeshData q = CBL_FetchVisibleVertex(vertexID);
    CBLFrame frame = CBL_BuildFrame(q);

    // Redux: the same expression as CBL_ForwardVertex, so the two passes agree on the clip position bit for bit.
    o.positionCS = TransformWorldToHClip(q.position);
    o.uvHeight = float3(q.uv, q.height.w);
    o.positionWS = q.position;
    o.tangentWS = frame.tangentWS;
    o.bitangentWS = frame.bitangentWS;
    o.normalWS = frame.normalWS;
    o.normalOS = q.normal;
#if defined(CBL_DECALS_PACKED4)
    o.triangleData = BucketedQuadInfoDecalIndices[vertexID / 3u];
#endif
    return o;
}

// ---------------------------------------------------------------------------
// Height-map gradients and decals
// ---------------------------------------------------------------------------
struct CBLHeightDiffs
{
    float2 large;
    float2 mid;
    float2 sz3;
    float2 sz4;
    float2 aux;
    float2 global;  // REDUX_GRADIENCE only
};

struct CBLHeightAccum
{
    float4 large;
    float4 med;
    float4 sz3;
    float4 sz4;
};

struct CBLHeightSampleCtx
{
    float2 faceUV;
    float2 faceDdx;
    float2 faceDdy;
    float2 localUV;
    float2 localDdx;
    float2 localDdy;
    float  hmNormYBlend;
};

float4 CBL_SampleAndBlendHeight(TEXTURE2D_PARAM(tex, samp), float uvScale, CBLHeightSampleCtx ctx)
{
    float4 face = 0.0;
    float4 local = 0.0;
    [branch]
    if (ctx.hmNormYBlend > 0.0)
        face = SAMPLE_TEXTURE2D_GRAD(tex, samp, ctx.faceUV * uvScale, ctx.faceDdx * uvScale, ctx.faceDdy * uvScale);
    [branch]
    if (ctx.hmNormYBlend < 1.0)
        local = SAMPLE_TEXTURE2D_GRAD(tex, samp, ctx.localUV * uvScale, ctx.localDdx * uvScale, ctx.localDdy * uvScale);
    return lerp(local, face, ctx.hmNormYBlend);
}

// One decal applied to the prepass: moves the gradient diffs toward the decal's gradient and bends
// the running normal (quaternion from the geometric normal, or the decal normal outright).
void CBL_ApplyOneDecal(uint slot, float3 localPos, float3 localPosDdx, float3 localPosDdy, float decalFade, float3 geomNormalWS,
                       inout CBLHeightDiffs diffs, inout float3 nrmAccum)
{
    DecalInstance decal = decalInstances[slot];
    float2 decalLocal = CBL_DecalLocal(decal, float4(localPos, 1.0));
    if (!(distance(localPos, decal.position) < SphereRadius && all(abs(decalLocal) < 0.5)))
        return;

    float2 decalUV = saturate(decalLocal + 0.5);
    float decalIndex = (float)decal.index;
    float2 uvDdx, uvDdy;
    CBL_DecalUVGradients(decal, localPosDdx, localPosDdy, uvDdx, uvDdy);

    float4 decalAlbedoSample = SAMPLE_TEXTURE2D_ARRAY_GRAD(_DecalAlbedo, sampler_LinearRepeat, decalUV, decalIndex, uvDdx, uvDdy);
    float decalMaskValue = (decal.UseTextureAlphaMask != 0)
        ? SAMPLE_TEXTURE2D_ARRAY_GRAD(_DecalAlphaMask, sampler_LinearRepeat, decalUV, decalIndex, uvDdx, uvDdy).x
        : 1.0;
    float decalEdgeFade = CBL_DecalEdgeFade(decal, decalUV);
    float decalMaskFinal = (decal.UseTextureHeightmapFade != 0)
        ? decalMaskValue * min(decalEdgeFade + decalEdgeFade, 1.0)
        : decalMaskValue;

    float2 decalAlbedoDiff = decalAlbedoSample.xy - decalAlbedoSample.zw;
    float decalBlendFactor = decalFade * (decal.GradientOpacity * decalMaskFinal);

    // Decal-space normal to world: TBN rows (DecalRight, DecalForward, DecalUp), then PQS to world.
    float3 decalDecNrm = CBL_DecodeDxt5nm(SAMPLE_TEXTURE2D_ARRAY_GRAD(_DecalNormalSAO, sampler_LinearRepeat, decalUV, decalIndex, uvDdx, uvDdy));
    float3 decalTbnNrm = mul(decalDecNrm, float3x3(decal.DecalRight, decal.DecalForward, decal.DecalUp));
    float3 decalWorldNrm = normalize(mul((float3x3)_PQSToWorld, decalTbnNrm));

    // Half-arc quaternion from the geometric normal to the decal normal, applied to the running normal.
    float quatDot1 = dot(geomNormalWS, decalWorldNrm) + 1.0;
    float quatLen = sqrt(max(quatDot1 + quatDot1, 1e-8));
    float3 quatCross = (geomNormalWS.yzx * decalWorldNrm.zxy - decalWorldNrm.yzx * geomNormalWS.zxy) / quatLen;
    float quatW = quatDot1 / quatLen;
    float quatDiag = quatW * quatW - dot(quatCross, quatCross);
    float quatNdotP = dot(quatCross, nrmAccum);
    float3 quatRotated = (quatW + quatW) * cross(quatCross, nrmAccum) + nrmAccum * quatDiag + (quatNdotP + quatNdotP) * quatCross;
    float3 decalDirNrm = (decal.NormalBlend != 0) ? decalWorldNrm : quatRotated;
    float3 decalBlendedNrm = decal.NormalOpacity * (decalMaskFinal * decalDirNrm) * decalFade + nrmAccum;

    diffs.aux = lerp(diffs.aux, decalAlbedoDiff, decalBlendFactor);
    diffs.large = lerp(diffs.large, decalAlbedoDiff, decalBlendFactor);
    diffs.mid = lerp(diffs.mid, decalAlbedoDiff, decalBlendFactor);
    nrmAccum = normalize(decalBlendedNrm);
}

void CBL_ApplyDecals(inout CBLHeightDiffs diffs, inout float3 nrmAccum, float3 localPos, float3 localPosDdx, float3 localPosDdy,
                     float3 geomNormalWS, float decalFade, uint triangleData)
{
#if defined(DECALS_ENABLED) && (defined(CBL_DECALS_PACKED4) || defined(CBL_DECALS_INFINITE))
    [branch]
    if (decalFade == 0.0)
        return;
#endif
#if defined(DECALS_ENABLED) && defined(CBL_DECALS_PACKED4)
    [unroll]
    for (uint i = 0u; i < 4u; ++i)
    {
        uint slot = (triangleData >> (i * 8u)) & 0xFFu;
        [branch]
        if (slot != 0xFFu)
            CBL_ApplyOneDecal(slot, localPos, localPosDdx, localPosDdy, decalFade, geomNormalWS, diffs, nrmAccum);
    }
#elif defined(DECALS_ENABLED) && defined(CBL_DECALS_INFINITE)
    uint count = (uint)max(decalInstanceCount, 0.0);
    [loop]
    for (uint i = 0u; i < count; ++i)
        CBL_ApplyOneDecal(i, localPos, localPosDdx, localPosDdy, decalFade, geomNormalWS, diffs, nrmAccum);
#endif
}

// ---------------------------------------------------------------------------
// Per-layer weights (LAYERS4)
// ---------------------------------------------------------------------------

// Squared-ramp trapezoid window with its enable, from a layer's packed _CBLLayerFade entries. The three pieces meet
// with both sides counted, so an axis exactly on the centre or the end of the plateau weighs 2 as in stock.
// One layer's term of a subzone family sum: the normal scaled by its subzone filter, and a zero weight when the
// filter times the biome weight is under 0.001.
float4 CBL_SubzoneNormalTerm(CBLNormalLayer l, float szFilter, float biomeWeight, float cameraDist)
{
    l.normal *= szFilter;
    return CBL_LayerNormalTerm(l, biomeWeight * step(0.001, szFilter * biomeWeight), cameraDist);
}

float CBL_FadeWindow(float axis, float4 window, float4 ramp)
{
    float fi = saturate((axis - window.x) * ramp.x);
    float fo = 1.0 - saturate((axis - window.z) * ramp.y);
    float w = step(axis, window.w) * step(window.z, axis) * fo * fo
            + step(window.y, axis) * step(axis, window.z)
            + fi * fi * step(window.x, axis) * step(axis, window.y);
    return w * ramp.z + ramp.w;
}

// One layer, ungated: height window times slope window. layer is channel * 4 + layer.
float CBL_LayerWeight(float height, uint layer, float4 gradWeights, float tintGw, float tintRw, CBLHeightDiffs diffs)
{
    float heightW = CBL_FadeWindow(height, _CBLLayerFade[layer * 4], _CBLLayerFade[layer * 4 + 1]);
    float2 grad = diffs.sz4 * tintGw
                + diffs.sz3 * tintRw
                + diffs.mid * gradWeights.z
                + diffs.aux * gradWeights.x
                + diffs.large * gradWeights.y;
#if defined(REDUX_GRADIENCE)
    // Redux encoding: true (dh/du, dh/dv), the slope is the angle of the composed gradient.
    grad += diffs.global;
    float slopeAng = degrees(atan(length(grad)));
#else
    float slopeAng = min(length(grad), 1.0) * 90.0;
#endif
    float slopeW = CBL_FadeWindow(slopeAng, _CBLLayerFade[layer * 4 + 2], _CBLLayerFade[layer * 4 + 3]);
    return heightW * slopeW;
}

float4 CBL_ChannelLayerWeights(uint channel, bool biomeActive, float4 biomeChan, float4 gateProduct, float height,
                               float4 gradWeights1, float4 gradWeights2, float4 gradWeights3, float4 gradWeights4,
                               float4 tintGw4, float4 tintRw4, CBLHeightDiffs diffs)
{
    // One branch for the channel, so its four layers are worked out side by side. A layer with no biome or no weight
    // is zeroed after.
    float4 w = 0.0;
    [branch]
    if (biomeActive)
    {
        w = float4(
            CBL_LayerWeight(height, channel * 4, gradWeights1, tintGw4.x, tintRw4.x, diffs),
            CBL_LayerWeight(height, channel * 4 + 1, gradWeights2, tintGw4.y, tintRw4.y, diffs),
            CBL_LayerWeight(height, channel * 4 + 2, gradWeights3, tintGw4.z, tintRw4.z, diffs),
            CBL_LayerWeight(height, channel * 4 + 3, gradWeights4, tintGw4.w, tintRw4.w, diffs));
        bool4 layerOn = biomeChan >= 0.0 && gateProduct > 0.0;
        w = layerOn ? w : 0.0;
    }
    return w;
}

// CI is the channel's index into the _CBL arrays (R G B A = 0 to 3). The subzone tint alphas are subzones G (1) and R (0).
#define CBL_CH_LAYER4(A, CI) A[(CI) * 4], A[(CI) * 4 + 1], A[(CI) * 4 + 2], A[(CI) * 4 + 3]
#define CBL_CH_TINT_ALPHA(CI, S) float4(_CBLSubzoneTint[(CI) * 16 + (S)].w, _CBLSubzoneTint[(CI) * 16 + 4 + (S)].w, \
    _CBLSubzoneTint[(CI) * 16 + 8 + (S)].w, _CBLSubzoneTint[(CI) * 16 + 12 + (S)].w)
#if defined(SUB_ZONES_ENABLED)
    #define CBL_LAYERS4(CI, active) CBL_ChannelLayerWeights( \
        CI, active, _CBLBiome[CI], \
        _CBLEnable[CI] * float4( \
            dot(subzoneWeight, _CBLSubzoneWeight[(CI) * 4]), \
            dot(subzoneWeight, _CBLSubzoneWeight[(CI) * 4 + 1]), \
            dot(subzoneWeight, _CBLSubzoneWeight[(CI) * 4 + 2]), \
            dot(subzoneWeight, _CBLSubzoneWeight[(CI) * 4 + 3])), \
        height, \
        CBL_CH_LAYER4(_CBLBiomeGradMapWeights, CI), \
        CBL_CH_TINT_ALPHA(CI, 1), \
        CBL_CH_TINT_ALPHA(CI, 0), \
        diffs)
#else
    #define CBL_LAYERS4(CI, active) CBL_ChannelLayerWeights( \
        CI, active, _CBLBiome[CI], _CBLHeightWeight[CI] * _CBLEnable[CI], height, \
        CBL_CH_LAYER4(_CBLBiomeGradMapWeights, CI), \
        (float4)0, (float4)0, \
        diffs)
#endif

// ---------------------------------------------------------------------------
// Fragment
// ---------------------------------------------------------------------------
float _PqsAllowLayerWeightEarlyOut;
float _PqsPrepassDistanceState;
#if defined(CBL_NORMALS_ONLY)
#include "Packages/com.unity.render-pipelines.universal/ShaderLibrary/GBufferCommon.hlsl"
float _PqsNormalsOct;
half4 CBL_PrepassFragment(CBLPrepassVaryings i) : SV_Target0
#else
float _PqsPackedPrepassNormal;

float4 CBL_StorePrepassNormal(float3 normalWS)
{
    // Alpha distinguishes a written normal from a cleared texel in the packed target.
    return float4(_PqsPackedPrepassNormal > 0.5 ? saturate(normalWS * 0.5 + 0.5) : normalWS, 1.0);
}

CBLPrepassOutput CBL_PrepassFragment(CBLPrepassVaryings i)
#endif
{
    CBL_DitherAlphaTest(i.positionCS.xy);
    float2 uv = i.uvHeight.xy;
    CBLFrame frame;
    frame.tangentWS = i.tangentWS;
    frame.bitangentWS = i.bitangentWS;
    frame.normalWS = i.normalWS;

    // Both paths need the scaled map. Keep its implicit derivatives outside distance-dependent control flow.
    float3 ts = CBL_DecodeDxt5nm(SAMPLE_TEXTURE2D(_NormalScaledTex, sampler_LinearRepeat, uv));
    float3 mapNormal = normalize(frame.tangentWS * ts.x + frame.bitangentWS * ts.y + frame.normalWS * ts.z);
#if defined(CBL_DECALS_NONE)
    // The CPU proved the fade for the whole draw, so this exit cannot strand a detail lane's derivatives.
    [branch]
#if defined(CBL_NORMALS_ONLY)
    if (_PqsPrepassDistanceState >= 1.0)
    {
        float3 normal = normalize(mapNormal);
        return half4(_PqsNormalsOct > 0.5 ? PackGBufferNormal(normal) : normal, 0.0);
    }
#else
    if (_PqsAllowLayerWeightEarlyOut > 0.5 && _PqsPrepassDistanceState >= 2.0)
    {
        CBLPrepassOutput o = (CBLPrepassOutput)0;
        o.normal = CBL_StorePrepassNormal(mapNormal);
        return o;
    }
#endif
#endif

    float2 uvDdx = ddx(uv), uvDdy = ddy(uv);
    float3 worldPos = i.positionWS;
    float cameraDist = distance(_WorldSpaceCameraPos, worldPos);
    float normalFade = CBL_RampFade(cameraDist, _NormalScaledFadeParams);
    float albedoFade = CBL_RampFade(cameraDist, _AlbedoScaledFadeParams);
    float packedFade = CBL_RampFade(cameraDist, _PackedScaledFadeParams);
#if defined(DECALS_ENABLED) && (defined(CBL_DECALS_PACKED4) || defined(CBL_DECALS_INFINITE))
    float decalFade = CBL_DecalFade(cameraDist);
#else
    const float decalFade = 0.0;
#endif

    // Capture gradients before the per-pixel distance branch can diverge within a pixel quad.
    float3 localPos = mul(_PQSToLocal, float4(worldPos, 1.0)).xyz;
    float3 localPosDdx = ddx(localPos);
    float3 localPosDdy = ddy(localPos);
    float2 uvFace = float2(2.0 * uv.x, uv.y);
    float3 normLocalPos = normalize(localPos);
    float2 normLocalHalf = normLocalPos.xz * 0.5;
    float2 faceDdx = ddx(uvFace), faceDdy = ddy(uvFace);
    float2 polarDdx = ddx(normLocalHalf), polarDdy = ddy(normLocalHalf);
    float2 faceDdxCoarse = ddx_coarse(uvFace), faceDdyCoarse = ddy_coarse(uvFace);
    float2 polarDdxCoarse = ddx_coarse(normLocalHalf), polarDdyCoarse = ddy_coarse(normLocalHalf);

    float3 scaledNormal = normalFade == 1.0 ? mapNormal : lerp(frame.normalWS, mapNormal, normalFade);
    [branch]
#if defined(CBL_NORMALS_ONLY)
    if (normalFade >= 1.0 && decalFade <= 0.0)
    {
        float3 normal = normalize(scaledNormal);
        return half4(_PqsNormalsOct > 0.5 ? PackGBufferNormal(normal) : normal, 0.0);
    }
#else
    // Weighted overlays and diagnostic checkpoints still need the authored weights at any distance.
    if (_PqsAllowLayerWeightEarlyOut > 0.5 && normalFade >= 1.0 && albedoFade >= 1.0 && packedFade >= 1.0 && decalFade <= 0.0)
    {
        CBLPrepassOutput o = (CBLPrepassOutput)0;
        o.normal = CBL_StorePrepassNormal(scaledNormal);
        return o;
    }
#endif

    // Triplanar setup on PQS-space planes for the Mid normals.
    float3 objectNormal = i.normalOS;
    float3 objNorm = normalize(objectNormal);
    float3 triWeightRaw = pow(abs(objNorm), abs(_TriplanarContrast) * TriplanarContrastBoost);
    float3 triWeight = triWeightRaw / max(triWeightRaw.x + triWeightRaw.y + triWeightRaw.z, 0.001);
    float3 triSign = float3(sign(objNorm.xy), objNorm.z >= 0.0 ? 1.0 : -1.0);
    float2 triUVScale = _TriplanarUVScaleOffset.xy * 0.01;
    float2 triUV_YZ = float2(localPos.z, localPos.y) * triUVScale + _TriplanarUVScaleOffset.zw;
    float2 triUV_XZ = float2(localPos.x, localPos.z) * triUVScale + _TriplanarUVScaleOffset.zw;
    float2 triUV_XY = float2(localPos.x, localPos.y) * triUVScale + _TriplanarUVScaleOffset.zw;
    // Redux: plane UV gradients (ddx in xy, ddy in zw) from the gradients captured above, so the Mid normals sample
    // with explicit gradients inside their branches and each plane can be skipped when its weight is zero.
    float4 triGrad_YZ = float4(localPosDdx.zy, localPosDdy.zy) * triUVScale.xyxy;
    float4 triGrad_XZ = float4(localPosDdx.xz, localPosDdy.xz) * triUVScale.xyxy;
    float4 triGrad_XY = float4(localPosDdx.xy, localPosDdy.xy) * triUVScale.xyxy;

    // Planar (Large / subzone) context: cube-face UV and pole-projected local UV.
    float absY = abs(normLocalPos.y);

    CBLNormalSampleCtx normCtx;
    normCtx.faceUV = uvFace;
    normCtx.faceDdx = faceDdxCoarse;
    normCtx.faceDdy = faceDdyCoarse;
    normCtx.localUV = normLocalHalf;
    normCtx.localDdx = polarDdxCoarse;
    normCtx.localDdy = polarDdyCoarse;
    normCtx.normLocalPos = normLocalPos;
    normCtx.triSignYNorm = sign(normLocalPos.y);
    normCtx.normYBlend = CBL_PolarFaceBlend(1.0 - absY * absY * absY);

    float4 biomeMask = SAMPLE_TEXTURE2D_GRAD(_BiomeMaskTex, sampler_LinearRepeat, uv, uvDdx, uvDdy);
    float4 biomeWeightNorm = biomeMask / max(biomeMask.x + biomeMask.y + biomeMask.z + biomeMask.w, 0.001);
    float4 subzoneWeight = SAMPLE_TEXTURE2D_GRAD(_SubzoneMaskTex, sampler_LinearRepeat, uv, uvDdx, uvDdy);
    float invBiomeWeightSum = 1.0 / max(biomeWeightNorm.x + biomeWeightNorm.y + biomeWeightNorm.z + biomeWeightNorm.w, 0.001);
    float4 hmBiomeWeight = invBiomeWeightSum * biomeWeightNorm;

    // Redux: each layer folds into its family's sum as soon as it is sampled, so four floats per family stay live
    // instead of every layer's normal and fade. A channel with no biome weight skips its normal samples, which
    // BlendLayerNormal weights by zero. The biome mask is exactly zero over wide areas, so whole waves skip together.
    float4 midSum = 0.0, largeSum = 0.0;
#if defined(SUB_ZONES_ENABLED)
    // dot(subzone weight, filter) per family and channel. Scales each layer normal, and a layer whose filter times
    // biome weight is under 0.001 adds nothing to BlendLayerNormal's weight.
    #define CBL_SZ_FILTER(PRE) float4( \
        dot(subzoneWeight, _##PRE##RSubzoneFilter), dot(subzoneWeight, _##PRE##GSubzoneFilter), \
        dot(subzoneWeight, _##PRE##BSubzoneFilter), dot(subzoneWeight, _##PRE##ASubzoneFilter))
    float4 largeSzFilter = CBL_SZ_FILTER(Large);
    float4 midSzFilter = CBL_SZ_FILTER(Mid);
    float4 sz3SzFilter = CBL_SZ_FILTER(Subzone3);
    float4 sz4SzFilter = CBL_SZ_FILTER(Subzone4);
    #undef CBL_SZ_FILTER

    float4 sz3Sum = 0.0, sz4Sum = 0.0;
    #define CBL_TERM(layer, szF, idx) CBL_SubzoneNormalTerm(layer, (szF).idx, biomeWeightNorm.idx, cameraDist)
    #define CBL_NORMAL_FILTER(szF, idx) (biomeWeightNorm.idx * (szF).idx >= 0.001)
    #define CBL_SAMPLE_SUBZONE_NORMALS(C, idx) \
        [branch] if (CBL_RampFade(cameraDist, _Subzone3Normal##C##FadeParams) > 0.0 && biomeWeightNorm.idx * sz3SzFilter.idx >= 0.001 && _Subzone3NormalIndices.idx >= 0.0) \
            sz3Sum += CBL_TERM(CBL_SampleArrayNormal(TEXTURE2D_ARRAY_ARGS(_SubZonesNormalTextureArray, sampler_LinearRepeat), _Subzone3Normal##C##UVParams, _Subzone3Normal##C##FadeParams, _Subzone3NormalIndices.idx, normCtx, frame, (float3x3)_PQSToWorld), sz3SzFilter, idx); \
        [branch] if (CBL_RampFade(cameraDist, _Subzone4Normal##C##FadeParams) > 0.0 && biomeWeightNorm.idx * sz4SzFilter.idx >= 0.001 && _Subzone4NormalIndices.idx >= 0.0) \
            sz4Sum += CBL_TERM(CBL_SampleArrayNormal(TEXTURE2D_ARRAY_ARGS(_SubZonesNormalTextureArray, sampler_LinearRepeat), _Subzone4Normal##C##UVParams, _Subzone4Normal##C##FadeParams, _Subzone4NormalIndices.idx, normCtx, frame, (float3x3)_PQSToWorld), sz4SzFilter, idx);
#else
    #define CBL_TERM(layer, szF, idx) CBL_LayerNormalTerm(layer, biomeWeightNorm.idx, cameraDist)
    #define CBL_SAMPLE_SUBZONE_NORMALS(C, idx)
    #define CBL_NORMAL_FILTER(szF, idx) true
#endif
    #define CBL_SAMPLE_CHANNEL_NORMALS(C, idx) \
        [branch] \
        if (biomeWeightNorm.idx > 0.0) \
        { \
            [branch] if (CBL_RampFade(cameraDist, _MidNormal##C##FadeParams) > 0.0 && CBL_NORMAL_FILTER(midSzFilter, idx)) \
                midSum += CBL_TERM(CBL_SampleMidNormal(TEXTURE2D_ARGS(_MidNormal##C, sampler_LinearRepeat), _MidNormal##C##UVParams, _MidNormal##C##FadeParams, objNorm, objectNormal, triWeight, triSign, triUV_YZ, triUV_XZ, triUV_XY, (float3x3)_PQSToWorld, triGrad_YZ, triGrad_XZ, triGrad_XY), midSzFilter, idx); \
            [branch] if (CBL_RampFade(cameraDist, _LargeNormal##C##FadeParams) > 0.0 && CBL_NORMAL_FILTER(largeSzFilter, idx)) \
                largeSum += CBL_TERM(CBL_SampleLargeNormal(TEXTURE2D_ARGS(_LargeNormal##C, sampler_LinearRepeat), _LargeNormal##C##UVParams, _LargeNormal##C##FadeParams, normCtx, frame, (float3x3)_PQSToWorld), largeSzFilter, idx); \
            CBL_SAMPLE_SUBZONE_NORMALS(C, idx) \
        }
    [branch]
    if (normalFade < 1.0)
    {
        CBL_SAMPLE_CHANNEL_NORMALS(R, x)
        CBL_SAMPLE_CHANNEL_NORMALS(G, y)
        CBL_SAMPLE_CHANNEL_NORMALS(B, z)
        CBL_SAMPLE_CHANNEL_NORMALS(A, w)
    }
    #undef CBL_SAMPLE_CHANNEL_NORMALS
    #undef CBL_SAMPLE_SUBZONE_NORMALS
    #undef CBL_NORMAL_FILTER
    #undef CBL_TERM

#if defined(SUB_ZONES_ENABLED)
    // Subzone blend order: scaled -> Subzone4 -> Subzone3 -> Mid -> Large.
    float3 blendedNorm = CBL_BlendSummedNormal(scaledNormal, sz4Sum, frame.normalWS, normalFade);
    blendedNorm = CBL_BlendSummedNormal(blendedNorm, sz3Sum, frame.normalWS, normalFade);
    blendedNorm = CBL_BlendSummedNormal(blendedNorm, midSum, frame.normalWS, normalFade);
    blendedNorm = CBL_BlendSummedNormal(blendedNorm, largeSum, frame.normalWS, normalFade);
#else
    // Blend order: scaled -> Mid -> Large.
    float3 blendedNorm = CBL_BlendSummedNormal(scaledNormal, midSum, frame.normalWS, normalFade);
    blendedNorm = CBL_BlendSummedNormal(blendedNorm, largeSum, frame.normalWS, normalFade);
#endif

    // Height-map gradients, per biome channel weighted by hmBiomeWeight.
    CBLHeightSampleCtx hmCtx;
    hmCtx.faceUV = uvFace;
    hmCtx.localUV = normLocalHalf;
    hmCtx.faceDdx = faceDdx;
    hmCtx.faceDdy = faceDdy;
    hmCtx.localDdx = polarDdx;
    hmCtx.localDdy = polarDdy;
    float absY2 = absY * absY;
    hmCtx.hmNormYBlend = CBL_PolarFaceBlend(1.0 - absY * absY2 * absY2);

    CBLHeightAccum hm = (CBLHeightAccum)0;
    // A skipped family stays zero, which only differs from a sampled one where its layer weight is zero.
    // Redux: PqsRender packs which families each channel's layers can read into _CBLChannelHeightMask, and the pixel
    // adds up the channels with biome weight. A family no such layer reads contributes diffs times zero to
    // CBL_LayerWeight, so its height maps need not be sampled. An unset material (all zero) skips them as well.
    bool4 heightBiomeOn = biomeWeightNorm > 0.0;
    float4 heightMaskNone = 0.0;
    float4 heightMask = (heightBiomeOn.x ? _CBLChannelHeightMask[0] : heightMaskNone)
                      + (heightBiomeOn.y ? _CBLChannelHeightMask[1] : heightMaskNone)
                      + (heightBiomeOn.z ? _CBLChannelHeightMask[2] : heightMaskNone)
                      + (heightBiomeOn.w ? _CBLChannelHeightMask[3] : heightMaskNone);
    bool4 heightUsed = heightMask > 0.5;
#if defined(SUB_ZONES_ENABLED)
    #define CBL_ACCUM_HEIGHT(C, idx) \
        [branch] if (0.001 < hmBiomeWeight.idx) \
        { \
            [branch] if (heightUsed.x && largeSzFilter.idx != 0.0) \
                hm.large += hmBiomeWeight.idx * largeSzFilter.idx * CBL_SampleAndBlendHeight(TEXTURE2D_ARGS(_LargeGradience##C, sampler_LinearRepeat), _LargeHeightMapUVScales.idx, hmCtx); \
            [branch] if (heightUsed.y && midSzFilter.idx != 0.0) \
                hm.med += hmBiomeWeight.idx * midSzFilter.idx * CBL_SampleAndBlendHeight(TEXTURE2D_ARGS(_MidGradience##C, sampler_LinearRepeat), _MediumHeightMapUVScales.idx, hmCtx); \
            [branch] if (heightUsed.z && sz3SzFilter.idx != 0.0) \
                hm.sz3 += hmBiomeWeight.idx * sz3SzFilter.idx * CBL_SampleAndBlendHeight(TEXTURE2D_ARGS(_Subzone3Gradience##C, sampler_LinearRepeat), _Subzone3HeightMapUVScales.idx, hmCtx); \
            [branch] if (heightUsed.w && sz4SzFilter.idx != 0.0) \
                hm.sz4 += hmBiomeWeight.idx * sz4SzFilter.idx * CBL_SampleAndBlendHeight(TEXTURE2D_ARGS(_Subzone4Gradience##C, sampler_LinearRepeat), _Subzone4HeightMapUVScales.idx, hmCtx); \
        }
#else
    #define CBL_ACCUM_HEIGHT(C, idx) \
        [branch] if (0.001 < hmBiomeWeight.idx) \
        { \
            [branch] if (heightUsed.x) \
                hm.large += hmBiomeWeight.idx * CBL_SampleAndBlendHeight(TEXTURE2D_ARGS(_LargeGradience##C, sampler_LinearRepeat), _LargeHeightMapUVScales.idx, hmCtx); \
            [branch] if (heightUsed.y) \
                hm.med += hmBiomeWeight.idx * CBL_SampleAndBlendHeight(TEXTURE2D_ARGS(_MidGradience##C, sampler_LinearRepeat), _MediumHeightMapUVScales.idx, hmCtx); \
        }
#endif
    CBL_ACCUM_HEIGHT(R, x)
    CBL_ACCUM_HEIGHT(G, y)
    CBL_ACCUM_HEIGHT(B, z)
    CBL_ACCUM_HEIGHT(A, w)
    #undef CBL_ACCUM_HEIGHT

    CBLHeightDiffs diffs;
#if defined(REDUX_GRADIENCE)
    // Redux two-channel encoding (du, dv) * 0.5 + 0.5.
    diffs.large = (hm.large.xy - 0.5) * 2.0;
    diffs.mid = (hm.med.xy - 0.5) * 2.0;
    diffs.global = (SAMPLE_TEXTURE2D_GRAD(_GlobalGradienceTex, sampler_LinearRepeat, uv, uvDdx, uvDdy).xy - 0.5) * 2.0;
#else
    diffs.large = hm.large.xy - hm.large.zw;
    diffs.mid = hm.med.xy - hm.med.zw;
    diffs.global = (float2)0;
#endif
#if defined(SUB_ZONES_ENABLED)
    diffs.sz3 = hm.sz3.xy - hm.sz3.zw;
    diffs.sz4 = hm.sz4.xy - hm.sz4.zw;
    // The runtime binds the biome mask to a second slot in the subzone variant.
    diffs.aux = biomeMask.xy - biomeMask.zw;
#else
    diffs.sz3 = (float2)0;
    diffs.sz4 = (float2)0;
    diffs.aux = subzoneWeight.xy - subzoneWeight.zw;
#endif

#if defined(CBL_DECALS_PACKED4)
    uint triangleData = i.triangleData;
#else
    uint triangleData = 0u;
#endif
    CBL_ApplyDecals(diffs, blendedNorm, localPos, localPosDdx, localPosDdy, frame.normalWS, decalFade, triangleData);

    bool4 biomeActive = biomeWeightNorm > 0.0;
    float height = i.uvHeight.z;

#if defined(CBL_NORMALS_ONLY)
    float3 normal = normalize(blendedNorm);
    return half4(_PqsNormalsOct > 0.5 ? PackGBufferNormal(normal) : normal, 0.0);
#else
    CBLPrepassOutput o;
    o.tex0 = CBL_LAYERS4(0, biomeActive.x);
    o.tex1 = CBL_LAYERS4(1, biomeActive.y);
    o.tex2 = CBL_LAYERS4(2, biomeActive.z);
    o.tex3 = CBL_LAYERS4(3, biomeActive.w);
    o.normal = CBL_StorePrepassNormal(blendedNorm);
    return o;
#endif
}

#endif // KSP2_CELESTIALBODY_LOCAL_PREPASS_INCLUDED
