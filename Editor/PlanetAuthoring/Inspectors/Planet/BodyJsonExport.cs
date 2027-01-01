using System;
using System.IO;
using System.Reflection;
using KSP;
using KSP.IO;
using Ksp2UnityTools.Editor.API;
using Ksp2UnityTools.Editor.IO;
using Ksp2UnityTools.Editor.Modding;
using Ksp2UnityTools.Editor.PlanetAuthoring.Authoring;
using Newtonsoft.Json;
using Newtonsoft.Json.Linq;
using UnityEditor;
using UnityEditor.AddressableAssets.Settings;

namespace Ksp2UnityTools.Editor.PlanetAuthoring.Inspectors.Planet
{
    /// <summary>
    /// Where a body's saved JSON stands against the body as it is now.
    /// </summary>
    public enum BodyJsonState
    {
        /// <summary>The body is not saved as a prefab, so it has nowhere to write its JSON.</summary>
        NoPrefab,

        /// <summary>No JSON has been saved.</summary>
        Missing,

        /// <summary>The saved JSON differs from the body.</summary>
        OutOfDate,

        /// <summary>The saved JSON matches the body.</summary>
        Saved,

        /// <summary>The serialized body ID is missing or cannot be used in a file name.</summary>
        InvalidName,

        /// <summary>The game cannot discover this file in its body's content group.</summary>
        Unregistered,

        /// <summary>The mod already supplies this body through a different file.</summary>
        RegisteredElsewhere,

        /// <summary>The source definition includes data that does not live on the Scaled prefab.</summary>
        SourceDefined,
    }

    /// <summary>
    /// Writes and registers a body's JSON and reports whether the saved copy is current.
    /// </summary>
    public static class BodyJsonExport
    {
        private const string CELESTIAL_BODIES_LABEL = "celestial_bodies";
        private const string STOCK_DEFINITIONS = PlanetAuthoringNaming.STOCK_BODIES_ROOT + "/Definitions/";

        private static bool _ioInitialized;

        internal static bool IsValidBodyName(string name) =>
            !string.IsNullOrWhiteSpace(name) && name.Trim() == name && name.IndexOfAny(Path.GetInvalidFileNameChars()) < 0;

        // A mod may register its body JSON by hand under a different file name. Match the
        // serialized ID the game loads, then take feature labels from that same entry.
        internal static AddressableAssetEntry FindDefinition(CoreCelestialBodyData body, Mod mod, bool forOrbit = false)
        {
            string path = GetPath(body);
            AddressableAssetEntry entry = path != null ? AssetFeatureLabels.EntryOf(path) : null;
            if (mod == null)
                return entry;

            string id = body.Core.data.bodyName;
            if (!forOrbit && entry != null && entry.parentGroup == mod.celestialBodiesGroup && DefinesBody(entry, id))
                return entry;

            AddressableAssetEntry match = null;
            foreach (AddressableAssetGroup group in mod.AllGroups)
            {
                if (group == null)
                    continue;

                foreach (AddressableAssetEntry candidate in group.entries)
                {
                    if (!DefinesBody(candidate, id))
                        continue;
                    if (!forOrbit)
                        return candidate;

                    // One generated patch cannot express different conditions for the same moon.
                    if (match != null && CelestialBodyOrbitAuthoring.FeatureSelectors(match.labels, mod.id) !=
                        CelestialBodyOrbitAuthoring.FeatureSelectors(candidate.labels, mod.id))
                    {
                        throw new InvalidOperationException(
                            $"'{match.AssetPath}' and '{candidate.AssetPath}' define '{id}' with different feature conditions. " +
                            "Use matching feature labels or write the galaxy patches by hand."
                        );
                    }
                    match = candidate;
                }
            }
            return match;
        }

        private static bool DefinesBody(AddressableAssetEntry entry, string id) =>
            entry.labels.Contains(CELESTIAL_BODIES_LABEL) && File.Exists(entry.AssetPath) && DefinesBody(entry.AssetPath, id);

        private static bool DefinesBody(string path, string id)
        {
            try
            {
                return JObject.Parse(File.ReadAllText(path))["data"] is JObject data &&
                    data["bodyName"] is JValue { Value: string name } && name == id;
            }
            catch (JsonException)
            {
                // An unrelated malformed file cannot identify this body. The build still
                // rejects an orbit with no readable definition for its own ID.
                return false;
            }
        }

        /// <summary>
        /// Gets the expected path of the body's JSON.
        /// </summary>
        /// <param name="body">The body.</param>
        /// <returns>The asset path, or null when the body is not saved as a prefab.</returns>
        public static string GetPath(CoreCelestialBodyData body)
        {
            string prefabPath = body != null ? PathUtils.GetPrefabOrAssetPath(body, body.gameObject) : null;
            if (string.IsNullOrEmpty(prefabPath))
                return null;

            string name = body.Core?.data?.bodyName;
            if (!IsValidBodyName(name))
                return null;

            // A copied prefab with the old ID must not resolve back to the original body.
            if (prefabPath == $"{PlanetAuthoringNaming.STOCK_BODIES_ROOT}/Prefabs/{PlanetAuthoringNaming.ScaledPrefab(name)}")
                return $"{STOCK_DEFINITIONS}{name}.json";

            return $"{Path.GetDirectoryName(prefabPath)?.Replace('\\', '/')}/{name}.json";
        }

        /// <summary>
        /// Compares the body with its saved JSON.
        /// </summary>
        /// <param name="body">The body.</param>
        /// <returns>The JSON's state.</returns>
        public static BodyJsonState GetState(CoreCelestialBodyData body)
        {
            if (body != null && !IsValidBodyName(body.Core?.data?.bodyName))
                return BodyJsonState.InvalidName;

            string path = GetPath(body);
            if (path == null)
                return BodyJsonState.NoPrefab;

            Mod mod = PlanetAuthoringAddressables.FindCachedParentMod(body);
            AddressableAssetEntry entry = FindDefinition(body, mod);
            if (entry != null && entry.AssetPath != path)
                return BodyJsonState.RegisteredElsewhere;
            if (!File.Exists(path))
                return BodyJsonState.Missing;
            if (entry == null || !entry.labels.Contains(CELESTIAL_BODIES_LABEL))
                return BodyJsonState.Unregistered;
            if (path.StartsWith(STOCK_DEFINITIONS, StringComparison.Ordinal))
                return DefinesBody(entry, body.Data.bodyName) ? BodyJsonState.SourceDefined : BodyJsonState.Unregistered;

            return Serialize(body) == File.ReadAllText(path) ? BodyJsonState.Saved : BodyJsonState.OutOfDate;
        }

        /// <summary>
        /// Writes the body's JSON and makes it addressable with the celestial_bodies label.
        /// </summary>
        /// <param name="body">The body.</param>
        /// <returns>The message to show.</returns>
        public static string Save(CoreCelestialBodyData body)
        {
            if (body != null && !IsValidBodyName(body.Core?.data?.bodyName))
                return "Choose a valid body name without path characters or leading or trailing spaces before saving its JSON.";

            string path = GetPath(body);
            if (path == null || body.Core == null)
                return "Save the body as a prefab before writing its JSON.";

            // For example, Kerbin's KSC simulation objects exist only in the definition.
            if (path.StartsWith(STOCK_DEFINITIONS, StringComparison.Ordinal))
                return $"Edit '{path}' directly. The stock definition contains data that is absent from the Scaled prefab.";

            Mod mod = PlanetAuthoringAddressables.FindCachedParentMod(body);
            AddressableAssetEntry entry = FindDefinition(body, mod);
            if (entry != null && entry.AssetPath != path)
                return $"'{body.Data.bodyName}' is already registered at '{entry.AssetPath}'. Update that file or give this body a unique name.";

            if (File.Exists(path) && !DefinesBody(path, body.Data.bodyName))
                return $"Cannot verify that '{path}' defines '{body.Data.bodyName}'. Check the existing JSON or move it before saving.";

            Directory.CreateDirectory(Path.GetDirectoryName(path) ?? "Assets");
            File.WriteAllText(path, Serialize(body));
            AssetDatabase.ImportAsset(path);

            // Keep the existing group, address and feature labels on already registered files.
            if (entry != null && entry.labels.Contains(CELESTIAL_BODIES_LABEL))
                return $"Saved {path}.";

            AddressableAssetGroup group = PlanetAuthoringAddressables.ResolveCelestialBodiesGroup(body);
            if (group == null)
                return $"Saved {path}. No Celestial Bodies addressables group was found, so make it addressable by hand.";

            AddressablesTools.MakeAddressable(group, path, $"{body.Data.bodyName}.json", CELESTIAL_BODIES_LABEL);
            AssetDatabase.SaveAssets();
            return $"Saved {path}.";
        }

        private static string Serialize(CoreCelestialBodyData body)
        {
            EnsureIoInitialized();
            string json = IOProvider.ToJson(body.Core, new JsonSerializerSettings { ReferenceLoopHandling = ReferenceLoopHandling.Ignore });
            return JObject.Parse(json).ToString(Formatting.Indented);
        }

        // IOProvider registers its converters in an internal Init the editor never runs.
        private static void EnsureIoInitialized()
        {
            if (_ioInitialized)
                return;

            typeof(IOProvider).GetMethod("Init", BindingFlags.Static | BindingFlags.Public | BindingFlags.NonPublic)
                ?.Invoke(null, Array.Empty<object>());
            _ioInitialized = true;
        }
    }
}
