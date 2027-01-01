using System;
using System.Collections.Generic;
using KSP;
using KSP.Rendering.Planets;
using KSP.Sim.Definitions;
using Redux.Planets;
using Unity.Collections;
using Unity.Jobs;
using Unity.Mathematics;
using UnityEditor;
using UnityEngine;
using Object = UnityEngine.Object;

namespace Ksp2UnityTools.Editor.PlanetAuthoring.Tools
{
    /// <summary>
    /// Samples a kilometre grid and refines the highest and lowest candidates to metre spacing.
    /// </summary>
    internal static class TerrainHeightRangeCalculator
    {
        private const double COARSE_STEP_METERS = 1000.0;
        private const int CANDIDATES = 100;
        private const double PRECISION_METERS = 1.0;
        private const int BATCH_SIZE = 32768;
        private const double HEIGHT_MARGIN = 10.0;

        public readonly struct Result
        {
            public readonly bool Success;
            public readonly bool Cancelled;
            public readonly double MinHeight;
            public readonly double MaxHeight;
            public readonly long SampleCount;
            public readonly string FailureReason;

            // The denser project bake can find peaks between these samples. Match its minimum
            // headroom on uneven ground while keeping a flat reference surface exact.
            internal double MaximumBound => MaxHeight > MinHeight ? Math.Ceiling(MaxHeight + HEIGHT_MARGIN) : MaxHeight;

            private Result(bool success, bool cancelled, double min, double max, long samples, string reason)
            {
                Success = success;
                Cancelled = cancelled;
                MinHeight = min;
                MaxHeight = max;
                SampleCount = samples;
                FailureReason = reason;
            }

            public static Result Ok(double min, double max, long samples) => new(true, false, min, max, samples, null);
            public static Result Cancel(long samples) => new(false, true, 0, 0, samples, null);
            public static Result Fail(string reason) => new(false, false, 0, 0, 0, reason);
        }

        /// <summary>
        /// Samples the authored heightmaps without decals and returns elevations relative to sea level.
        /// </summary>
        /// <param name="pqs">The local sphere, which can be a prefab with no active preview.</param>
        /// <param name="body">The body being edited, or null to use the sphere's current body.</param>
        /// <returns>The measured range, a cancellation, or an explanation of the missing inputs.</returns>
        public static Result Compute(PQS pqs, CoreCelestialBodyData body = null)
        {
            if (pqs == null)
                return Result.Fail("This body has no PQS.");
            if (body == null)
            {
                body = pqs.CoreCelestialBodyData;
            }

            // Both the inspector and the validation report use this path. The window that
            // started the sweep need not still be open when it finishes.
            try
            {
                return Measure(PlanetAuthoringSession.AuthoredData(pqs), body != null ? body.Data : null,
                    (message, progress) => EditorUtility.DisplayCancelableProgressBar("Recalculating terrain range", message, progress));
            }
            finally
            {
                EditorUtility.ClearProgressBar();
            }
        }

        internal static Result Measure(PQSData data, CelestialBodyData body, Func<string, float, bool> cancel)
        {
            if (data == null || data.heightMapInfo == null || data.heightMapInfo.globalHeightMap == null)
                return Result.Fail("Assign a global heightmap before sampling the terrain.");
            if (body == null || !double.IsFinite(body.radius) || body.radius <= 0.0 ||
                Math.Ceiling(2.0 * Math.PI * body.radius / COARSE_STEP_METERS) > int.MaxValue)
                return Result.Fail("The body radius is missing or outside the supported sampling range.");
            if (!double.IsFinite(body.oceanAltitude) || !float.IsFinite((float)body.TerrainHeightMultiplier))
                return Result.Fail("Ocean altitude and terrain height multiplier must be finite.");
            if (cancel("Preparing heightmaps...", 0f))
                return Result.Cancel(0);

            // Asset validation also works without a renderer. Never scale the authored asset
            // in place or sample a preview copy that already has the multiplier applied.
            PQSData scaled = null;
            TerrainHeightSamplerCache cache = TerrainHeightSamplerCache.Create(data);
            try
            {
                scaled = BodySurfaceBakerOperation.ResolveHeightInputs(data, (float)body.TerrainHeightMultiplier);
                TerrainHeightSampler sampler = cache.Build(scaled.heightMapInfo, body.radius, body.oceanAltitude, 0.0, null, false);
                return Sweep(ref sampler, body.radius, body.oceanAltitude, cancel);
            }
            catch (ObjectDisposedException)
            {
                return Result.Fail("Terrain data changed during the sweep. Try again after the editor stabilizes.");
            }
            finally
            {
                Object.DestroyImmediate(cache);
                if (scaled != null && scaled != data)
                {
                    Object.DestroyImmediate(scaled);
                }
            }
        }

        private readonly struct Candidate
        {
            public readonly double Latitude;
            public readonly double Longitude;
            public readonly float Height;

            public Candidate(double latitude, double longitude, float height)
            {
                Latitude = latitude;
                Longitude = longitude;
                Height = height;
            }
        }

        private static Result Sweep(ref TerrainHeightSampler sampler, double radius, double oceanAltitude,
            Func<string, float, bool> cancel)
        {
            int latSteps = Math.Max(2, (int)Math.Ceiling(Math.PI * radius / COARSE_STEP_METERS));
            int lonSteps = Math.Max(2, (int)Math.Ceiling(2.0 * Math.PI * radius / COARSE_STEP_METERS));
            double latStep = 180.0 / latSteps;
            double lonStep = 360.0 / lonSteps;
            long total = (long)(latSteps + 1) * lonSteps;
            int capacity = (int)Math.Min(total, BATCH_SIZE);
            var maxima = new List<Candidate>(CANDIDATES + 1);
            var minima = new List<Candidate>(CANDIDATES + 1);
            long samples = 0;

            // Bound memory and cancellation latency independently of the size of the planet.
            // Finish the job before calling the editor or returning the sampler's native data.
            using var directions = new NativeArray<float3>(capacity, Allocator.TempJob, NativeArrayOptions.UninitializedMemory);
            using var heights = new NativeArray<float>(capacity, Allocator.TempJob, NativeArrayOptions.UninitializedMemory);
            var job = new TerrainHeightJob { Sampler = sampler, Directions = directions, Heights = heights };
            while (samples < total)
            {
                int count = (int)Math.Min(capacity, total - samples);
                for (int i = 0; i < count; i++)
                {
                    long index = samples + i;
                    job.Directions[i] = Direction(-90.0 + index / lonSteps * latStep, -180.0 + index % lonSteps * lonStep);
                }

                job.Schedule(count, 128).Complete();
                for (int i = 0; i < count; i++)
                {
                    float height = heights[i];
                    if (!float.IsFinite(height))
                        return Result.Fail("A terrain sample was not finite. Check the heightmap scales.");

                    bool high = maxima.Count < CANDIDATES || height > maxima[^1].Height;
                    bool low = minima.Count < CANDIDATES || height < minima[^1].Height;
                    if (!high && !low)
                        continue;

                    long index = samples + i;
                    var candidate = new Candidate(-90.0 + index / lonSteps * latStep, -180.0 + index % lonSteps * lonStep, height);
                    if (high)
                    {
                        Insert(maxima, candidate, true);
                    }
                    if (low)
                    {
                        Insert(minima, candidate, false);
                    }
                }

                samples += count;
                if (cancel($"Coarse sweep: {samples:N0} of {total:N0} samples", 0.95f * samples / total))
                    return Result.Cancel(samples);
            }

            double min = minima[0].Height;
            double max = maxima[0].Height;
            double step = Math.Min(180.0, COARSE_STEP_METERS / radius * 180.0 / Math.PI);
            int seedCount = maxima.Count + minima.Count;
            for (int i = 0; i < seedCount; i++)
            {
                if (i % 10 == 0 && cancel($"Refining terrain: {i} of {seedCount} locations", 0.95f + 0.05f * i / seedCount))
                    return Result.Cancel(samples);

                bool high = i < maxima.Count;
                Candidate seed = high ? maxima[i] : minima[i - maxima.Count];
                float height = Refine(ref sampler, seed, step, radius, high, ref samples);
                if (!float.IsFinite(height))
                    return Result.Fail("A refined terrain sample was not finite. Check the heightmap scales.");

                max = Math.Max(max, height);
                min = Math.Min(min, height);
            }

            if (cancel($"Finished sampling {samples:N0} points", 1f))
                return Result.Cancel(samples);

            // The job returns metres above the base sphere. Sea level is oceanAltitude above it.
            return Result.Ok(min - oceanAltitude, max - oceanAltitude, samples);
        }

        private static void Insert(List<Candidate> seeds, Candidate candidate, bool high)
        {
            int index = seeds.Count;
            while (index > 0 && (high ? candidate.Height > seeds[index - 1].Height : candidate.Height < seeds[index - 1].Height))
            {
                index--;
            }
            seeds.Insert(index, candidate);
            if (seeds.Count > CANDIDATES)
            {
                seeds.RemoveAt(CANDIDATES);
            }
        }

        private static float Refine(ref TerrainHeightSampler sampler, Candidate best, double step, double radius,
            bool high, ref long samples)
        {
            while (step * Math.PI / 180.0 * radius > PRECISION_METERS)
            {
                step *= 0.5;
                Candidate center = best;
                for (int y = -1; y <= 1; y++)
                {
                    for (int x = -1; x <= 1; x++)
                    {
                        if (x == 0 && y == 0)
                            continue;

                        double latitude = Math.Clamp(center.Latitude + y * step, -90.0, 90.0);
                        double longitude = (center.Longitude + x * step + 540.0) % 360.0 - 180.0;
                        float height = TerrainHeightSampler.SampleCompiled(ref sampler, Direction(latitude, longitude));
                        samples++;
                        if (!float.IsFinite(height))
                            return height;
                        if (high ? height > best.Height : height < best.Height)
                        {
                            best = new Candidate(latitude, longitude, height);
                        }
                    }
                }
            }

            return best.Height;
        }

        private static float3 Direction(double latitude, double longitude)
        {
            // Match the single precision radial vector normalized by PQS.GetSurfaceHeight.
            Vector3 radial = LatLon.GetRelSurfaceNVector(latitude, longitude);
            Vector3d direction = ((Vector3d)radial).normalized;
            return new float3((float)direction.x, (float)direction.y, (float)direction.z);
        }
    }
}
