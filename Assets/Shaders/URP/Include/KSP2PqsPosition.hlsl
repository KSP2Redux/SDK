#ifndef KSP2_PQS_POSITION_INCLUDED
#define KSP2_PQS_POSITION_INCLUDED

// A resident terrain stream stores a unit direction in Position and the terrain height in Height.w.
// A legacy stream supplies a world position in Position and leaves the toggle at zero.
float _PqsUseLocalPosition;
float4x4 _PqsMeshToWorld;
float4 _PqsMeshOriginAndBaseRadius;

float3 KSP2_PqsWorldPosition(float3 direction, float height, float4x4 meshToWorld, float4 originAndBaseRadius)
{
    // Rotate the unit direction before applying its radius. Rotating the already-rounded local vertex in
    // Height.xyz instead can shift a vertex near the floating origin by several centimeters.
    float3 worldDir = float3(dot(meshToWorld[0].xyz, direction), dot(meshToWorld[1].xyz, direction),
                            dot(meshToWorld[2].xyz, direction));
    // Match kernel 6's two MADs. Do not let a compiler combine radius and height before adding the origin.
    precise float3 worldPosition = mad(worldDir, height, mad(worldDir, originAndBaseRadius.w, originAndBaseRadius.xyz));
    return worldPosition;
}

float3 KSP2_PqsResolvePosition(float3 position, float height)
{
    [branch]
    if (_PqsUseLocalPosition != 0.0)
        return KSP2_PqsWorldPosition(position, height, _PqsMeshToWorld, _PqsMeshOriginAndBaseRadius);
    return position;
}

#endif
