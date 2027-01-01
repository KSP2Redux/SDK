using System.IO;
using KSP;
using KSP.Rendering.Planets;
using KSP.Sim.impl;
using UnityEditor;
using UnityEngine;
using UnityEngine.Pool;

namespace Ksp2UnityTools.Editor.PlanetAuthoring.Tools
{
    /// <summary>
    /// Locates the celestial body (CoreCelestialBodyData) and PQS for a given component in the
    /// sibling-scene-root authoring layout, where Scaled and Local prefabs are sibling scene roots
    /// rather than parent / child.
    /// </summary>
    /// <remarks>
    /// Sibling roots are paired only when the authoring scene has one body and one PQS.
    /// In play mode the game holds every body at once, so a live body and its PQS are
    /// matched through the <see cref="CelestialBodyBehavior" /> that loaded them instead.
    /// </remarks>
    public static class BodyResolver
    {
        /// <summary>
        /// Returns the body for the authoring scene that <paramref name="hint" /> belongs to.
        /// </summary>
        /// <param name="hint">Any component or scene object in the authoring scene.</param>
        /// <returns>The body, or null if none was found.</returns>
        public static CoreCelestialBodyData FindBody(Component hint)
        {
            if (hint == null) return null;
            if (Application.isPlaying && hint is PQS livePqs && livePqs.CoreCelestialBodyData != null)
                return livePqs.CoreCelestialBodyData;
            // GetComponentInParent includes the hint itself, so this also covers hint-IS-body.
            var body = hint.GetComponentInParent<CoreCelestialBodyData>(true);
            if (body != null || Application.isPlaying)
                return body;
            if (hint is PQS pqs && FindPqsInScene(hint.gameObject) != pqs)
                return null;

            return FindBodyInScene(hint.gameObject);
        }

        /// <summary>
        /// Returns the PQS for the authoring scene that <paramref name="body" /> belongs to.
        /// </summary>
        /// <param name="body">The body whose scene to search.</param>
        /// <returns>The PQS, or null if none was found.</returns>
        public static PQS FindPqs(CoreCelestialBodyData body)
        {
            if (body == null) return null;
            var pqs = Application.isPlaying ? FindLivePqs(body) : null;
            if (pqs != null) return pqs;
            pqs = body.GetComponentInChildren<PQS>(true);
            if (pqs != null || Application.isPlaying)
                return pqs;
            if (FindBodyInScene(body.gameObject) != body)
                return null;

            return FindPqsInScene(body.gameObject);
        }

        /// <summary>
        /// Returns the PQS for <paramref name="body" />, searching the scene first and falling back
        /// to loading the Local prefab from disk via <c>body.Data.assetKeySimulation</c>. Useful
        /// when the body is selected as a prefab asset (no scene open) or for editor operations
        /// that should work without an active authoring scene.
        /// </summary>
        /// <param name="body">The body to resolve a PQS for.</param>
        /// <returns>The PQS, or null if none was found.</returns>
        public static PQS FindPqsIncludingAsset(CoreCelestialBodyData body)
        {
            if (body == null) return null;
            var pqs = FindPqs(body);
            if (pqs != null) return pqs;
            var bodyAssetPath = AssetDatabase.GetAssetPath(body);
            if (string.IsNullOrEmpty(bodyAssetPath)) return null;
            var folder = Path.GetDirectoryName(bodyAssetPath)?.Replace('\\', '/');
            var simKey = body.Data?.assetKeySimulation;
            if (string.IsNullOrEmpty(folder) || string.IsNullOrEmpty(simKey)) return null;
            var localPrefab = AssetDatabase.LoadAssetAtPath<GameObject>($"{folder}/{simKey}");
            // Some stock simulation prefabs, including Ike, have their own subfolder.
            if (localPrefab == null && folder == PlanetAuthoringNaming.STOCK_BODIES_ROOT + "/Prefabs" &&
                !string.IsNullOrEmpty(body.Data.bodyName) &&
                simKey == PlanetAuthoringNaming.CelestialPrefix + body.Data.bodyName + PlanetAuthoringNaming.SIMULATION_PREFAB_SUFFIX)
            {
                string directory = body.Data.bodyName.ToLowerInvariant();
                localPrefab = AssetDatabase.LoadAssetAtPath<GameObject>($"{PlanetAuthoringNaming.STOCK_BODIES_ROOT}/{directory}/Prefabs/{simKey}");
            }
            return localPrefab != null ? localPrefab.GetComponentInChildren<PQS>(true) : null;
        }

        // A copied Local prefab can still reference the original terrain. The ownership validator
        // reports it once, and fixes that write to the terrain or its material stay unavailable.
        internal static PQSData FindEditableData(CoreCelestialBodyData body)
        {
            PQSData data = PlanetAuthoringSession.AuthoredData(FindPqsIncludingAsset(body));
            return BodySurfaceBakerOperation.CheckPqsDataOwnership(body, data) == null ? data : null;
        }

        // A validation report can remain open while the author reassigns either asset.
        internal static bool CanEditSurface(CoreCelestialBodyData body, PQSData data, Material material) =>
            data != null && material != null && data.materialSettings?.surfaceMaterial == material && FindEditableData(body) == data;

        /// <summary>
        /// Returns the body for <paramref name="pqs" />, searching the scene first and falling back
        /// to loading the sibling Scaled prefab from disk by naming convention. Symmetric to
        /// <see cref="FindPqsIncludingAsset" />.
        /// </summary>
        /// <param name="pqs">The PQS to resolve a body for.</param>
        /// <returns>The body, or null if none was found.</returns>
        public static CoreCelestialBodyData FindBodyIncludingAsset(PQS pqs)
        {
            if (pqs == null) return null;
            var body = FindBody(pqs);
            if (body != null) return body;
            var pqsAssetPath = AssetDatabase.GetAssetPath(pqs);
            if (string.IsNullOrEmpty(pqsAssetPath)) return null;
            if (pqsAssetPath.StartsWith(PlanetAuthoringNaming.STOCK_BODIES_ROOT + "/", System.StringComparison.Ordinal) &&
                pqsAssetPath.EndsWith(PlanetAuthoringNaming.SIMULATION_PREFAB_SUFFIX, System.StringComparison.Ordinal))
            {
                string stem = Path.GetFileName(pqsAssetPath)[..^PlanetAuthoringNaming.SIMULATION_PREFAB_SUFFIX.Length];
                string path = $"{PlanetAuthoringNaming.STOCK_BODIES_ROOT}/Prefabs/{stem}{PlanetAuthoringNaming.ScaledPrefabSuffix}";
                var prefab = AssetDatabase.LoadAssetAtPath<GameObject>(path);
                var candidate = prefab != null ? prefab.GetComponentInChildren<CoreCelestialBodyData>(true) : null;
                return candidate != null && FindPqsIncludingAsset(candidate) == pqs ? candidate : null;
            }
            if (!pqsAssetPath.EndsWith(PlanetAuthoringNaming.LocalPrefabSuffix)) return null;
            var scaledPath = pqsAssetPath.Substring(0, pqsAssetPath.Length - PlanetAuthoringNaming.LocalPrefabSuffix.Length)
                + PlanetAuthoringNaming.ScaledPrefabSuffix;
            var scaledPrefab = AssetDatabase.LoadAssetAtPath<GameObject>(scaledPath);
            return scaledPrefab != null ? scaledPrefab.GetComponentInChildren<CoreCelestialBodyData>(true) : null;
        }

        /// <summary>
        /// Returns the body in the same scene as <paramref name="hint" />, scanning every scene root.
        /// </summary>
        /// <param name="hint">Any object in the scene to search.</param>
        /// <returns>The body, or null if none was found.</returns>
        public static CoreCelestialBodyData FindBodyInScene(GameObject hint) => FindInSceneRoots<CoreCelestialBodyData>(hint);

        /// <summary>
        /// Returns the PQS in the same scene as <paramref name="hint" />, scanning every scene root.
        /// </summary>
        /// <param name="hint">Any object in the scene to search.</param>
        /// <returns>The PQS, or null if none was found.</returns>
        public static PQS FindPqsInScene(GameObject hint) => FindInSceneRoots<PQS>(hint);

        // The behaviour that loaded a live body holds both its data and, once local space has loaded, its PQS.
        private static PQS FindLivePqs(CoreCelestialBodyData body)
        {
            foreach (CelestialBodyBehavior behavior in Object.FindObjectsByType<CelestialBodyBehavior>(FindObjectsInactive.Include))
            {
                if (behavior.CelestialBodyData == body && behavior.PqsController != null)
                    return behavior.PqsController;
            }

            return null;
        }

        private static T FindInSceneRoots<T>(GameObject hint) where T : Component
        {
            if (hint == null)
                return null;
            var scene = hint.scene;
            if (!scene.IsValid() || !scene.isLoaded)
                return null;

            // Validators and the inspector can run before preview checks the scene layout.
            using var rootLease = ListPool<GameObject>.Get(out var roots);
            using var resultLease = ListPool<T>.Get(out var results);
            scene.GetRootGameObjects(roots);
            T match = null;
            foreach (GameObject root in roots)
            {
                root.GetComponentsInChildren(true, results);
                if (results.Count == 0)
                    continue;
                if (match != null || results.Count != 1)
                    return null;

                match = results[0];
            }
            return match;
        }
    }
}
