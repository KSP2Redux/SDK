using System;
using System.Collections.Generic;
using System.IO;
using KSP;
using KSP.Sim;
using Ksp2UnityTools.Editor.API;
using Ksp2UnityTools.Editor.Modding;
using Ksp2UnityTools.Editor.PlanetAuthoring.Authoring;
using Ksp2UnityTools.Editor.PlanetAuthoring.ResourceMaps;
using Newtonsoft.Json;
using UnityEditor;
using UnityEditor.AddressableAssets;
using UnityEditor.AddressableAssets.Settings;
using UnityEngine;

namespace Ksp2UnityTools.Editor.PlanetAuthoring.Inspectors.Planet
{
    /// <summary>
    /// Where a body's place in the galaxy stands.
    /// </summary>
    public enum GalaxyEntryState
    {
        /// <summary>The body has no orbit, or no parent to orbit.</summary>
        NoOrbit,

        /// <summary>The body is in a mod, whose build writes the patch.</summary>
        BuiltWithMod,

        /// <summary>The project's checked-in patch has not been written.</summary>
        Missing,

        /// <summary>The project's checked-in patch differs from the orbit.</summary>
        OutOfDate,

        /// <summary>The project's checked-in patch matches the orbit.</summary>
        Written,

        /// <summary>The orbit cannot produce a usable galaxy entry.</summary>
        Invalid,

        /// <summary>The source galaxy already contains the body.</summary>
        SourceDefined,

        /// <summary>The body could not be found in the source galaxy.</summary>
        SourceMissing,
    }

    /// <summary>
    /// Puts a body in a galaxy: the patch built into a mod, or the checked-in patch a project without one keeps beside
    /// the body.
    /// </summary>
    public static class GalaxyEntry
    {
        /// <summary>
        /// The addressables label for legacy project patches.
        /// </summary>
        /// <remarks>
        /// Source projects load their galaxy directly and do not run these patches.
        /// </remarks>
        public const string PROJECT_PATCH_LABEL = "redux_patches";

        // The inspector refreshes every second. Read each definition once until the project changes.
        private static readonly Dictionary<string, HashSet<string>> SourceBodies = new(StringComparer.Ordinal);

        static GalaxyEntry() => EditorApplication.projectChanged += SourceBodies.Clear;

        internal static GalaxyEntryState SourceState(string key, string bodyName)
        {
            if (!SourceBodies.TryGetValue(key, out HashSet<string> names))
            {
                names = ReadSourceBodies(key);
                SourceBodies.Add(key, names);
            }

            return names.Contains(bodyName) ? GalaxyEntryState.SourceDefined : GalaxyEntryState.SourceMissing;
        }

        private static HashSet<string> ReadSourceBodies(string key)
        {
            var names = new HashSet<string>(StringComparer.Ordinal);
            AddressableAssetSettings settings = AddressableAssetSettingsDefaultObject.Settings;
            if (settings == null)
                return names;

            foreach (AddressableAssetGroup group in settings.groups)
            {
                if (group == null)
                    continue;

                foreach (AddressableAssetEntry entry in group.entries)
                {
                    if (entry.address != key)
                        continue;

                    var source = AssetDatabase.LoadAssetAtPath<TextAsset>(entry.AssetPath);
                    if (source == null)
                        continue;

                    try
                    {
                        var galaxy = JsonConvert.DeserializeObject<SerializedGalaxyDefinition>(source.text);
                        if (galaxy?.CelestialBodies == null)
                            return names;

                        foreach (SerializedCelestialBody body in galaxy.CelestialBodies)
                        {
                            if (!string.IsNullOrEmpty(body?.GUID))
                            {
                                names.Add(body.GUID);
                            }
                        }
                    }
                    catch (JsonException error)
                    {
                        Debug.LogWarning($"Cannot read galaxy '{key}' from {entry.AssetPath}: {error.Message}", source);
                    }
                    return names;
                }
            }
            return names;
        }

        internal static void ValidateForBuild(IEnumerable<CelestialBodyOrbitAuthoring> orbits, params string[] copiedFolders)
        {
            var paths = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            var bodies = new Dictionary<(string, string), CelestialBodyOrbitAuthoring>();
            foreach (CelestialBodyOrbitAuthoring orbit in orbits)
            {
                // Creating the sidecar starts a draft. Only a configured parent requests a patch.
                if (string.IsNullOrEmpty(orbit.ParentBody))
                    continue;

                string error = orbit.GetValidationError();
                if (error != null)
                    throw new InvalidOperationException($"{orbit.name}: {error}");
                if (!paths.Add(orbit.PathInMod))
                    throw new InvalidOperationException($"Multiple orbits would write '{orbit.PathInMod}'. Give each body a unique name.");

                Mod mod = FindMod(orbit);
                if (mod != null && BodyJsonExport.FindDefinition(orbit.ScaledPrefab.GetComponent<CoreCelestialBodyData>(), mod, forOrbit: true) == null)
                {
                    throw new InvalidOperationException(
                        $"The orbit for '{orbit.BodyName}' has no matching body definition registered in '{mod.id}'. " +
                        "Apply the Scaled prefab changes and use Save Body JSON before building."
                    );
                }

                foreach (string folder in copiedFolders)
                {
                    string path = Path.Combine(folder, orbit.PathInMod);
                    if (File.Exists(path))
                        throw new InvalidOperationException($"The orbit for '{orbit.BodyName}' would overwrite the copied patch '{path}'. Keep only one galaxy entry.");
                }

                bodies.Add((orbit.GalaxyKey, orbit.BodyName), orbit);
            }

            // Only the game sees patches from every installed mod. A parent outside this build
            // can be supplied by a dependency or by the galaxy definition itself.
            var chain = new HashSet<string>(StringComparer.Ordinal);
            foreach (CelestialBodyOrbitAuthoring orbit in bodies.Values)
            {
                chain.Clear();
                CelestialBodyOrbitAuthoring current = orbit;
                while (bodies.TryGetValue((orbit.GalaxyKey, current.ParentBody), out CelestialBodyOrbitAuthoring parent))
                {
                    if (!chain.Add(current.BodyName))
                        throw new InvalidOperationException($"Circular orbit in '{orbit.GalaxyKey}' between '{current.BodyName}' and its parent '{current.ParentBody}'.");

                    current = parent;
                }
            }
        }

        // Stock bodies, for suggesting a parent in a project that has no localization listing its bodies.
        private static readonly string[] STOCK_BODIES =
        {
            "Kerbol", "Moho", "Eve", "Gilly", "Kerbin", "Mun", "Minmus", "Duna", "Ike", "Dres",
            "Jool", "Laythe", "Vall", "Tylo", "Bop", "Pol", "Eeloo",
        };

        /// <summary>
        /// Gets the body's mod, or null for a body that belongs to the project itself.
        /// </summary>
        /// <param name="orbit">The body's orbit.</param>
        /// <returns>The mod, or null.</returns>
        public static Mod FindMod(CelestialBodyOrbitAuthoring orbit) => orbit != null ? KSP2UnityTools.FindParentMod(orbit) : null;

        /// <summary>
        /// Gets the path of the checked-in patch for a body outside any mod.
        /// </summary>
        /// <param name="orbit">The body's orbit.</param>
        /// <returns>The asset path, beside the body's Scaled prefab.</returns>
        public static string ProjectPatchPath(CelestialBodyOrbitAuthoring orbit)
        {
            string prefabPath = AssetDatabase.GetAssetPath(orbit.ScaledPrefab);
            return $"{Path.GetDirectoryName(prefabPath)?.Replace('\\', '/')}/{orbit.PatchFileName}";
        }

        /// <summary>
        /// Works out where the body's galaxy entry stands.
        /// </summary>
        /// <param name="orbit">The body's orbit, or null when it has none.</param>
        /// <returns>The entry's state.</returns>
        public static GalaxyEntryState GetState(CelestialBodyOrbitAuthoring orbit)
        {
            if (orbit == null)
                return GalaxyEntryState.NoOrbit;
            Mod mod = FindMod(orbit);
            if (mod == null && Redux.ReduxAssets.IsSourceOnly && EditorUtility.IsPersistent(orbit))
                return SourceState(orbit.GalaxyKey, orbit.BodyName);
            if (string.IsNullOrEmpty(orbit.ParentBody))
                return GalaxyEntryState.NoOrbit;
            if (!orbit.ShouldGenerate)
                return GalaxyEntryState.Invalid;
            if (mod != null)
                return GalaxyEntryState.BuiltWithMod;

            string path = ProjectPatchPath(orbit);
            if (!File.Exists(path))
                return GalaxyEntryState.Missing;

            if (AssetFeatureLabels.EntryOf(path)?.labels.Contains(PROJECT_PATCH_LABEL) != true)
                return GalaxyEntryState.Missing;
            return File.ReadAllText(path) == orbit.Generate() ? GalaxyEntryState.Written : GalaxyEntryState.OutOfDate;
        }

        /// <summary>
        /// Writes the checked-in patch for a body outside any mod, and registers it with the project's patch label.
        /// </summary>
        /// <param name="orbit">The body's orbit.</param>
        /// <returns>The message to show.</returns>
        public static string WriteProjectPatch(CelestialBodyOrbitAuthoring orbit)
        {
            if (orbit == null)
                return "Set a parent body before writing the galaxy patch.";

            string error = orbit.GetValidationError();
            if (error != null)
                return error;

            Mod mod = FindMod(orbit);
            if (mod != null)
                return $"{orbit.BodyName} is in the mod {mod.id}, whose build writes the patch as {orbit.PathInMod}.";
            if (Redux.ReduxAssets.IsSourceOnly)
                return $"Edit '{orbit.GalaxyKey}' directly. Source builds do not load generated project patches.";

            string path = ProjectPatchPath(orbit);
            if (string.IsNullOrEmpty(AssetDatabase.GetAssetPath(orbit.ScaledPrefab)))
                return "Save the Scaled prefab before writing the galaxy patch.";
            if (File.Exists(path) && !File.ReadAllText(path).Contains("Written by the planet inspector from "))
                return $"The existing file '{path}' was not generated by the planet inspector. Move it or edit the patch by hand.";
            File.WriteAllText(path, orbit.Generate());
            AssetDatabase.ImportAsset(path);

            // A patch already registered stays in its group, such as Redux's own patches in the Redux group.
            AddressableAssetSettings settings = AddressableAssetSettingsDefaultObject.Settings;
            AddressableAssetEntry existing = settings != null ? settings.FindAssetEntry(AssetDatabase.AssetPathToGUID(path)) : null;
            AddressableAssetGroup group = existing != null
                ? existing.parentGroup
                : PlanetAuthoringAddressables.ResolveCelestialBodiesGroup(orbit.ScaledPrefab);
            if (group == null)
                return $"Wrote {path}. No Celestial Bodies addressables group was found, so give it the {PROJECT_PATCH_LABEL} label by hand.";

            AddressablesTools.MakeAddressable(group, path, path, PROJECT_PATCH_LABEL);
            AssetDatabase.SaveAssets();
            return $"Wrote {path}.";
        }

        /// <summary>
        /// Gets the keys of the galaxy definitions a body could be added to: stock's, and the project's own.
        /// </summary>
        /// <returns>The keys, sorted.</returns>
        public static List<string> KnownGalaxyKeys()
        {
            var keys = new SortedSet<string>(StringComparer.Ordinal) { SerializedSavedGame.DEFAULT_GALAXY_DEFINITION_KEY };
            AddressableAssetSettings settings = AddressableAssetSettingsDefaultObject.Settings;
            if (settings == null)
                return new List<string>(keys);

            foreach (AddressableAssetGroup group in settings.groups)
            {
                if (group == null)
                    continue;

                foreach (AddressableAssetEntry entry in group.entries)
                {
                    // A galaxy is loaded by its asset name, which is the file name without its extension
                    if (entry.labels.Contains(SerializedGalaxyDefinition.GALAXY_DEFINITION_LABEL))
                    {
                        keys.Add(Path.GetFileNameWithoutExtension(entry.AssetPath));
                    }
                }
            }

            return new List<string>(keys);
        }

        /// <summary>
        /// Gets the names of the bodies a body could orbit: stock's, those the project's localization lists, and the
        /// project's own.
        /// </summary>
        /// <param name="exclude">A body name to leave out, usually the body being edited.</param>
        /// <returns>The names, sorted.</returns>
        public static List<string> KnownBodyNames(string exclude)
        {
            var names = new SortedSet<string>(STOCK_BODIES, StringComparer.OrdinalIgnoreCase);
            names.UnionWith(ResourceMapCatalog.GetCelestialBodyNames());
            foreach (string guid in AssetDatabase.FindAssets("t:Prefab Celestial"))
            {
                string path = AssetDatabase.GUIDToAssetPath(guid);
                if (!path.EndsWith(PlanetAuthoringNaming.ScaledPrefabSuffix))
                    continue;

                var prefab = AssetDatabase.LoadAssetAtPath<GameObject>(path);
                string bodyName = prefab != null && prefab.TryGetComponent(out CoreCelestialBodyData body) ? body.Core?.data?.bodyName : null;
                if (!string.IsNullOrEmpty(bodyName))
                {
                    names.Add(bodyName);
                }
            }

            names.Remove(exclude ?? string.Empty);
            return new List<string>(names);
        }
    }
}
