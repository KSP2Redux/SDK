// Hillaire local-space atmosphere composite (HillaireAtmosphereProfile.postShaderName).
// PostAtmosphereRenderHook draws this with the camera colour as _BlitTexture, or a copy when it must
// retain the camera attachment. View rays come from the URP inverse matrices instead of BRP frustum corners.
Shader "Hidden/KSP/HillaireAtmospherePost"
{
    Properties
    {
        _Transition ("Transition", Float) = 0
        [HideInInspector] _AtmosphereFroxelEnabled ("Atmosphere Froxels", Float) = 0
        [HideInInspector] _HillaireSkyViewEnabled ("Sky View LUT", Float) = 0
        [HideInInspector] _SunIntensity ("Incident Sun Intensity", Float) = 1
        [HideInInspector] _HillaireWriteWholeTarget ("Write Whole Target", Float) = 0
    }
    SubShader
    {
        Tags { "RenderPipeline" = "UniversalPipeline" "RenderType" = "Opaque" "Queue" = "Overlay" }
        Cull Off ZWrite Off ZTest Always
        Blend Off

        Pass
        {
            Name "HillaireComposite"

            HLSLPROGRAM
            #pragma target 4.5
            #pragma vertex Vert
            #pragma fragment frag
            #include "Packages/com.unity.render-pipelines.universal/ShaderLibrary/Core.hlsl"
            #include "Packages/com.unity.render-pipelines.core/Runtime/Utilities/Blit.hlsl"
            #include "Packages/com.unity.render-pipelines.universal/ShaderLibrary/DeclareDepthTexture.hlsl"
            #include "HillaireAtmosphereCommon.hlsl"
            #include "HillaireSkyView.hlsl"
            #include "AtmosphereFroxelSampling.hlsl"

            Texture2D<float4> _HillaireSkyViewLut;

            CBUFFER_START(UnityPerMaterial)
                float _Transition;
                float _SunIntensity;
                float _AtmosphereFroxelEnabled;
                float _HillaireSkyViewEnabled;
                float _HillaireWriteWholeTarget;
            CBUFFER_END

            float3 planet_center;
            TEXTURE2D(_OceanDepthTexture);

            static const float BAYER[16] =
            {
                0.0 / 16.0, 8.0 / 16.0, 2.0 / 16.0, 10.0 / 16.0,
                12.0 / 16.0, 4.0 / 16.0, 14.0 / 16.0, 6.0 / 16.0,
                3.0 / 16.0, 11.0 / 16.0, 1.0 / 16.0, 9.0 / 16.0,
                15.0 / 16.0, 7.0 / 16.0, 13.0 / 16.0, 5.0 / 16.0
            };

            // Jimenez's interleaved gradient noise, to place each pixel's samples differently along its ray.
            float HillaireInterleavedGradientNoise(float2 pixel)
            {
                return frac(52.9829189 * frac(dot(pixel, float2(0.06711056, 0.00583715))));
            }

            // The nearer of the scene and ocean depths, or none when both are the far plane.
            bool TrySceneDepth(float2 uv, out float rawDepth)
            {
                float scene = SampleSceneDepth(uv);
                float ocean = SAMPLE_TEXTURE2D_LOD(_OceanDepthTexture, sampler_PointClamp, uv, 0.0).r;
                #if defined(UNITY_REVERSED_Z)
                rawDepth = max(scene, ocean);
                return rawDepth > 0.0;
                #else
                rawDepth = min(scene, ocean);
                return rawDepth < 1.0;
                #endif
            }

            // Use the GPU projection that wrote the depth. At extreme clip ratios, rounding its _m22
            // to float shifts the reconstructed surface by over 150 km when using _ZBufferParams instead.
            float HillaireEyeDepth(float rawDepth)
            {
            #if defined(UNITY_REVERSED_Z)
                float zClip = rawDepth;
            #else
                float zClip = lerp(UNITY_NEAR_CLIP_VALUE, 1.0, rawDepth);
            #endif
                float denom = zClip + UNITY_MATRIX_P._m22;
                return abs(denom) < 1e-20 ? 1e20 : UNITY_MATRIX_P._m23 / denom;
            }

            // Unproject an interior depth. The far plane can give w = 0 at extreme clip ratios.
            float3 FarPlaneViewPosition(float2 uv)
            {
                float4 rayCS = ComputeClipSpacePosition(uv, 0.5);
                float4 rayVS = mul(UNITY_MATRIX_I_P, rayCS);
                return rayVS.xyz / rayVS.w;
            }

            bool HillaireSampleSky(float3 cameraKm, float3 direction, float3 sun, float tStart,
                out float3 luminance, out float3 transmittance)
            {
                luminance = 0.0;
                transmittance = 1.0;
                float radius = length(cameraKm);
                float mu = dot(direction, cameraKm) / radius;
                float horizon = HillaireHorizonCosine(radius, _HillaireBottomRadius);
                float top = radius > _HillaireTopRadius ? HillaireHorizonCosine(radius, _HillaireTopRadius) : 1.0;
                // The horizon moves between updates. Keep the two boundaries and the Mie peak on the direct path.
                if (radius <= _HillaireBottomRadius || mu - horizon <= 0.002 * (top - horizon) ||
                    (radius > _HillaireTopRadius && top - mu <= 0.002 * (top - horizon)))
                    return false;

                float3 start = cameraKm + direction * tStart;
                float startRadius = clamp(length(start), _HillaireBottomRadius, _HillaireTopRadius);
                luminance = _HillaireSkyViewLut.SampleLevel(sampler_LinearClamp, HillaireSkyUV(direction, cameraKm, sun), 0.0).rgb;
                transmittance = HillaireTransmittanceToTop(startRadius, dot(start, direction) / startRadius);
                return true;
            }

            float4 frag(Varyings input) : SV_Target
            {
                // Fades the post atmosphere out as the body's scaled shell takes over, the way stock's does.
                uint2 pixel = (uint2)input.positionCS.xy;
                bool skipsAtmosphere = _Transition >= 1.0 || 1.0 - _Transition < BAYER[(pixel.y & 3) * 4 + (pixel.x & 3)];
                if (skipsAtmosphere && _HillaireWriteWholeTarget < 0.5)
                    discard;

                float2 uv = input.texcoord;
                float4 sceneColor = SAMPLE_TEXTURE2D_X_LOD(_BlitTexture, sampler_PointClamp, uv, 0.0);
                if (skipsAtmosphere)
                    return sceneColor;
                float3 rayVS = FarPlaneViewPosition(uv);
                float3 cameraKm = (_WorldSpaceCameraPos - planet_center * 1000.0) * 0.001;
                float3 direction = normalize(mul((float3x3)UNITY_MATRIX_I_V, rayVS));
                float tAtmosphereNear;
                float tAtmosphereFar;
                if (!HillaireRaySphereInterval(cameraKm, direction, _HillaireTopRadius, tAtmosphereNear, tAtmosphereFar))
                {
                    return sceneColor;
                }

                float tStart = max(0.0, tAtmosphereNear);
                float tEnd = tAtmosphereFar;
                float tGround = HillaireRaySphereNearest(cameraKm, direction, _HillaireBottomRadius);
                bool hitsGround = tGround > 0.0 && tGround < tAtmosphereFar;
                if (hitsGround)
                {
                    tEnd = tGround;
                }

                float rawDepth;
                bool hasSceneDepth = TrySceneDepth(uv, rawDepth);
                float sceneDistanceKm = tEnd;
                if (hasSceneDepth)
                {
                    // Convert eye depth along view-space -Z to distance along the ray.
                    sceneDistanceKm = HillaireEyeDepth(rawDepth) * length(rayVS) / -rayVS.z * 0.001;
                    tEnd = min(tEnd, sceneDistanceKm);
                }

                if (tEnd <= tStart)
                {
                    return sceneColor;
                }

                float tMax = tEnd - tStart;
                float3 transmittance;
                float3 luminance;
                bool cached = false;
                float3 sun = HillaireSafeSunDirection();
                [branch]
                if (dot(direction, sun) < 0.995)
                {
                    if (hasSceneDepth && _AtmosphereFroxelEnabled > 0.5)
                    {
                        float start, end;
                        if (AtmosphereFroxelInterval(cameraKm, direction, _HillaireTopRadius, start, end))
                        {
                            bool froxelHitsGround = tGround > 0.0 && tGround < end;
                            if (froxelHitsGround)
                                end = tGround;
                            cached = AtmosphereSampleFroxel(uv, sceneDistanceKm, start, end, froxelHitsGround, luminance, transmittance);
                        }
                    }
                    else if (!hasSceneDepth && _HillaireSkyViewEnabled > 0.5 && !hitsGround)
                    {
                        cached = HillaireSampleSky(cameraKm, direction, sun, tStart, luminance, transmittance);
                    }
                }
                if (!cached)
                {
                    luminance = HillaireRayMarch(cameraKm + direction * tStart, direction, tMax,
                        HillaireSampleCount(tMax), HillaireInterleavedGradientNoise(input.positionCS.xy), transmittance);
                }

                // Stock's exposure, blended from its ground value to its top-of-atmosphere value by camera height.
                float bottomSq = _HillaireBottomRadius * _HillaireBottomRadius;
                float heightBlend = saturate((dot(cameraKm, cameraKm) - bottomSq) /
                    max(0.001, _HillaireTopRadius * _HillaireTopRadius - bottomSq));
                float exposure = lerp(_HillaireExposure.x, _HillaireExposure.y, heightBlend) * 0.1;

                float3 tintedTransmittance = lerp(
                    dot(transmittance, 1.0 / 3.0).xxx,
                    transmittance,
                    saturate(_HillaireTransmittanceTint));
                return float4(sceneColor.rgb * tintedTransmittance + luminance * exposure * _SunIntensity, sceneColor.a);
            }
            ENDHLSL
        }
    }
    FallBack Off
}
