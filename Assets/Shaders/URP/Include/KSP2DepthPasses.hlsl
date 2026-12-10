// KSP2DepthPasses.hlsl
//
// ShadowCaster, DepthOnly, DepthNormals and MotionVectors passes for KSP2 opaque and cutout shaders.
// Include after the shader's UnityPerMaterial block. For alpha-tested shaders, define
// KSP2_DEPTH_ALPHA_CLIP and a function float KSP2_DepthAlpha(float2 uv, float4 color) plus
// KSP2_DEPTH_UV(input) returning the UV it needs, before including this file.

#ifndef KSP2_URP_DEPTH_PASSES_INCLUDED
#define KSP2_URP_DEPTH_PASSES_INCLUDED

#include "Packages/com.unity.render-pipelines.universal/ShaderLibrary/Core.hlsl"
#include "Packages/com.unity.render-pipelines.universal/ShaderLibrary/Shadows.hlsl"
#include "KSP2VesselIndirect.hlsl"
#if defined(LOD_FADE_CROSSFADE)
    #include "Packages/com.unity.render-pipelines.universal/ShaderLibrary/LODCrossFade.hlsl"
#endif

struct KSP2DepthAttributes
{
    float4 positionOS : POSITION;
    float3 normalOS   : NORMAL;
    float4 tangentOS  : TANGENT;
    float2 uv0        : TEXCOORD0;
    float4 color      : COLOR;
#if defined(KSP2_VESSEL_INDIRECT)
    uint indirectInstance : SV_InstanceID;
#else
    UNITY_VERTEX_INPUT_INSTANCE_ID
#endif
};

struct KSP2DepthVaryings
{
    float4 positionCS : SV_POSITION;
    float2 uv         : TEXCOORD0;
    float3 normalWS   : TEXCOORD1;
    float4 color      : TEXCOORD2;
#if !defined(KSP2_VESSEL_INDIRECT)
    UNITY_VERTEX_INPUT_INSTANCE_ID
#endif
    UNITY_VERTEX_OUTPUT_STEREO
};

float3 _LightDirection;
float3 _LightPosition;
#if defined(KSP2_VESSEL_INDIRECT)
    // DepthOnly and DepthNormals share this vertex entry point. Indirect draws select the normal path per pass.
    float _Ksp2IndirectWriteDepthNormals;
#endif

void KSP2_DepthClip(KSP2DepthVaryings input)
{
#if defined(KSP2_DEPTH_ALPHA_CLIP)
    clip(KSP2_DepthAlpha(input.uv, input.color));
#endif
#if defined(LOD_FADE_CROSSFADE)
    LODFadeCrossFade(input.positionCS);
#endif
}

KSP2DepthVaryings KSP2_ShadowVertex(KSP2DepthAttributes input)
{
    KSP2DepthVaryings output = (KSP2DepthVaryings)0;
#if defined(KSP2_VESSEL_INDIRECT)
    uint slot = KSP2_IndirectPartSlot(input.indirectInstance);
    Ksp2IndirectAffine part = _Ksp2PartLocalPoses[slot];
    Ksp2IndirectAffine cluster = _Ksp2ClusterTransforms[_Ksp2PartVisuals[slot].clusterSlot].current;
    float3 positionWS = KSP2_IndirectPosition(cluster, part, input.positionOS.xyz) + _Ksp2IndirectCameraWorldPos;
    float3 normalWS = 0.0;
    UNITY_BRANCH if (_ShadowBias.y != 0.0)
    {
        float signDet;
        normalWS = KSP2_IndirectNormal(cluster, part, input.normalOS, signDet);
    }
#else
    UNITY_SETUP_INSTANCE_ID(input);
    UNITY_TRANSFER_INSTANCE_ID(input, output);
    float3 positionWS = TransformObjectToWorld(input.positionOS.xyz);
    float3 normalWS = TransformObjectToWorldNormal(input.normalOS);
#endif
    UNITY_INITIALIZE_VERTEX_OUTPUT_STEREO(output);
#if defined(_CASTING_PUNCTUAL_LIGHT_SHADOW)
    float3 lightDirectionWS = normalize(_LightPosition - positionWS);
#else
    float3 lightDirectionWS = _LightDirection;
#endif
    float4 positionCS = TransformWorldToHClip(ApplyShadowBias(positionWS, normalWS, lightDirectionWS));
    output.positionCS = ApplyShadowClamping(positionCS);
    output.uv = input.uv0;
    output.normalWS = normalWS;
    output.color = input.color;
    return output;
}

half4 KSP2_ShadowFragment(KSP2DepthVaryings input) : SV_Target
{
#if !defined(KSP2_VESSEL_INDIRECT)
    UNITY_SETUP_INSTANCE_ID(input);
#endif
    KSP2_DepthClip(input);
    return 0;
}

KSP2DepthVaryings KSP2_DepthVertex(KSP2DepthAttributes input)
{
    KSP2DepthVaryings output = (KSP2DepthVaryings)0;
#if defined(KSP2_VESSEL_INDIRECT)
    uint slot = KSP2_IndirectPartSlot(input.indirectInstance);
    Ksp2IndirectAffine part = _Ksp2PartLocalPoses[slot];
    Ksp2IndirectAffine cluster = _Ksp2ClusterTransforms[_Ksp2PartVisuals[slot].clusterSlot].current;
    output.positionCS = KSP2_IndirectClip(KSP2_IndirectPosition(cluster, part, input.positionOS.xyz));
    UNITY_BRANCH if (_Ksp2IndirectWriteDepthNormals != 0.0)
    {
        float signDet;
        output.normalWS = KSP2_IndirectNormal(cluster, part, input.normalOS, signDet);
    }
#else
    UNITY_SETUP_INSTANCE_ID(input);
    UNITY_TRANSFER_INSTANCE_ID(input, output);
    output.positionCS = TransformObjectToHClip(input.positionOS.xyz);
    output.normalWS = TransformObjectToWorldNormal(input.normalOS);
#endif
    UNITY_INITIALIZE_VERTEX_OUTPUT_STEREO(output);
    output.uv = input.uv0;
    output.color = input.color;
    return output;
}

half4 KSP2_DepthFragment(KSP2DepthVaryings input) : SV_Target
{
#if !defined(KSP2_VESSEL_INDIRECT)
    UNITY_SETUP_INSTANCE_ID(input);
#endif
    KSP2_DepthClip(input);
    return input.positionCS.z;
}

half4 KSP2_DepthNormalsFragment(KSP2DepthVaryings input) : SV_Target
{
#if !defined(KSP2_VESSEL_INDIRECT)
    UNITY_SETUP_INSTANCE_ID(input);
#endif
    KSP2_DepthClip(input);
    return half4(NormalizeNormalPerPixel(input.normalWS), 0.0);
}

// Object motion vectors for URP's MotionVectors pass, which draws only the renderers that moved this frame (the
// camera motion covers the rest). The same clip as the depth passes. The current position goes through the
// non-jittered view projection, the previous one through the renderer's previous model matrix and the previous view
// projection, as URP's ObjectMotionVectors.hlsl does: rigid and skinned motion, no vertex animation.
#include "Packages/com.unity.render-pipelines.universal/ShaderLibrary/MotionVectorsCommon.hlsl"

struct KSP2MotionVectorAttributes
{
    float4 positionOS  : POSITION;
    float2 uv0         : TEXCOORD0;
    float4 color       : COLOR;
#if defined(KSP2_VESSEL_INDIRECT)
    uint indirectInstance : SV_InstanceID;
#else
    float3 positionOld : TEXCOORD4;
    UNITY_VERTEX_INPUT_INSTANCE_ID
#endif
};

struct KSP2MotionVectorVaryings
{
    float4 positionCS                 : SV_POSITION;
    float4 positionCSNoJitter         : TEXCOORD0;
    float4 previousPositionCSNoJitter : TEXCOORD1;
    float2 uv                         : TEXCOORD2;
    float4 color                      : TEXCOORD3;
#if !defined(KSP2_VESSEL_INDIRECT)
    UNITY_VERTEX_INPUT_INSTANCE_ID
#endif
    UNITY_VERTEX_OUTPUT_STEREO
};

KSP2MotionVectorVaryings KSP2_MotionVectorVertex(KSP2MotionVectorAttributes input)
{
    KSP2MotionVectorVaryings output = (KSP2MotionVectorVaryings)0;
#if defined(KSP2_VESSEL_INDIRECT)
    uint slot = KSP2_IndirectPartSlot(input.indirectInstance);
    Ksp2IndirectAffine part = _Ksp2PartLocalPoses[slot];
    Ksp2IndirectCluster cluster = _Ksp2ClusterTransforms[_Ksp2PartVisuals[slot].clusterSlot];
    float3 current = KSP2_IndirectPosition(cluster.current, part, input.positionOS.xyz);
    output.positionCS = KSP2_IndirectClip(current);
    output.positionCSNoJitter = KSP2_IndirectMotionClip(_NonJitteredViewProjMatrix, _Ksp2IndirectCameraWorldPos, current);
    output.previousPositionCSNoJitter = output.positionCSNoJitter;
    if (cluster.historyCut == 0u)
    {
        float3 previous = KSP2_IndirectPosition(cluster.previous, part, input.positionOS.xyz);
        output.previousPositionCSNoJitter = KSP2_IndirectMotionClip(_PrevViewProjMatrix, _Ksp2IndirectPrevCameraWorldPos, previous);
    }
#else
    UNITY_SETUP_INSTANCE_ID(input);
    UNITY_TRANSFER_INSTANCE_ID(input, output);
    float4 positionOS = float4(input.positionOS.xyz, 1.0);
    output.positionCS = TransformObjectToHClip(positionOS.xyz);
    output.positionCSNoJitter = mul(_NonJitteredViewProjMatrix, mul(UNITY_MATRIX_M, positionOS));
    // Skinned renderers carry last frame's skinned position in TEXCOORD4.
    float4 previousPositionOS = unity_MotionVectorsParams.x == 1 ? float4(input.positionOld, 1.0) : positionOS;
    output.previousPositionCSNoJitter = mul(_PrevViewProjMatrix, mul(UNITY_PREV_MATRIX_M, previousPositionOS));
#endif
    UNITY_INITIALIZE_VERTEX_OUTPUT_STEREO(output);
    output.uv = input.uv0;
    output.color = input.color;
    return output;
}

float4 KSP2_MotionVectorFragment(KSP2MotionVectorVaryings input) : SV_Target
{
#if !defined(KSP2_VESSEL_INDIRECT)
    UNITY_SETUP_INSTANCE_ID(input);
#endif
#if defined(KSP2_DEPTH_ALPHA_CLIP)
    clip(KSP2_DepthAlpha(input.uv, input.color));
#endif
#if defined(LOD_FADE_CROSSFADE)
    LODFadeCrossFade(input.positionCS);
#endif
#if defined(KSP2_VESSEL_INDIRECT)
    // Explicit draws do not populate unity_MotionVectorsParams. Match URP's non-XR NDC-to-UV conversion.
    float2 motion = 0.5 * (input.positionCSNoJitter.xy / input.positionCSNoJitter.w -
        input.previousPositionCSNoJitter.xy / input.previousPositionCSNoJitter.w);
    #if UNITY_UV_STARTS_AT_TOP
        motion.y = -motion.y;
    #endif
    return float4(motion, 0.0, 0.0);
#else
    return float4(CalcNdcMotionVectorFromCsPositions(input.positionCSNoJitter, input.previousPositionCSNoJitter), 0.0, 0.0);
#endif
}

#endif // KSP2_URP_DEPTH_PASSES_INCLUDED
