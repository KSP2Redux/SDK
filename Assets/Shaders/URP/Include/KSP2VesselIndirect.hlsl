#ifndef KSP2_VESSEL_INDIRECT_INCLUDED
#define KSP2_VESSEL_INDIRECT_INCLUDED

#if defined(KSP2_VESSEL_INDIRECT)

// Four tightly packed float3 columns, not an HLSL cbuffer matrix.
struct Ksp2IndirectAffine
{
    float3 c0;
    float3 c1;
    float3 c2;
    float3 origin;
};

// Matches PartInstanceVisualRecord. The two C# half fields form one word.
struct Ksp2IndirectVisual
{
    uint clusterSlot;
    uint meshLodHandle;
    uint materialTableId;
    uint submeshMask;
    uint flags;
    uint thermalGlowAndAblation;
    uint paintId;
    uint triangleCountLod0;
};

struct Ksp2IndirectCluster
{
    Ksp2IndirectAffine current;
    Ksp2IndirectAffine previous;
    float4 localBoundsCenterRadius;
    uint clusterId;
    uint flags;
    uint topologyEpoch;
    uint historyCut;
};

// Bound once by the indirect render pass. These must stay outside UnityPerMaterial.
StructuredBuffer<uint> _Ksp2SortedPartSlots;
StructuredBuffer<Ksp2IndirectAffine> _Ksp2PartLocalPoses;
StructuredBuffer<Ksp2IndirectVisual> _Ksp2PartVisuals;
StructuredBuffer<Ksp2IndirectCluster> _Ksp2ClusterTransforms;
float3 _Ksp2IndirectCameraWorldPos;
float3 _Ksp2IndirectPrevCameraWorldPos;

// DrawMeshInstancedIndirect leaves native startInstance at zero. Keep the explicit offset because
// raw SV_InstanceID does not have portable base-instance semantics across D3D and Vulkan.
uint _Ksp2BatchFirstInstance;
uint _Ksp2IndirectRenderingLayer;

uint KSP2_IndirectPartSlot(uint instanceID)
{
    return _Ksp2SortedPartSlots[_Ksp2BatchFirstInstance + instanceID];
}

float3 KSP2_IndirectDirection(Ksp2IndirectAffine pose, float3 direction)
{
    return pose.c0 * direction.x + pose.c1 * direction.y + pose.c2 * direction.z;
}

float3 KSP2_IndirectPosition(Ksp2IndirectAffine cluster, Ksp2IndirectAffine part, float3 positionOS)
{
    return KSP2_IndirectDirection(cluster, KSP2_IndirectDirection(part, positionOS) + part.origin) + cluster.origin;
}

float3 KSP2_IndirectNormal(Ksp2IndirectAffine cluster, Ksp2IndirectAffine part, float3 normalOS, out float signDet)
{
    float3 a = cross(part.c1, part.c2);
    float3 b = cross(part.c2, part.c0);
    float3 c = cross(part.c0, part.c1);
    signDet = dot(part.c0, a) < 0.0 ? -1.0 : 1.0;
    return SafeNormalize(KSP2_IndirectDirection(cluster, (a * normalOS.x + b * normalOS.y + c * normalOS.z) * signDet));
}

float4 KSP2_IndirectClip(float3 positionRelWS)
{
    // URP's view matrix includes the translation. Rotate the small offset first so it is not lost when added to a large origin.
    float3 positionVS = mul((float3x3)GetWorldToViewMatrix(), positionRelWS) + TransformWorldToView(_Ksp2IndirectCameraWorldPos);
    return mul(GetViewToHClipMatrix(), float4(positionVS, 1.0));
}

float4 KSP2_IndirectMotionClip(float4x4 viewProjection, float3 originWS, float3 positionRelWS)
{
    return mul(viewProjection, float4(originWS, 1.0)) + mul(viewProjection, float4(positionRelWS, 0.0));
}

#endif
#endif
