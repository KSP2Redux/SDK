using System;
using System.IO;
using UnityEngine;

namespace Ksp2UnityTools.LinkedAddressables
{
    public sealed class LinkedAddressableRuntimeManifest : ScriptableObject
    {
        public const string ResourcePath =
            "ReduxSDK/LinkedAddressableRuntimeManifest";

        public string SourceId;
        public string SourceRoot;
        public string CatalogId;
        public string CatalogHash;
        public string CatalogFileName;
        public string SettingsFileName;
        public bool CopySourceToPlayer;
        public string CopiedSourceRelativePath;
        public string StagedExternalMetadataRelativePath;
        public string ContentDirectoryName;
        public string SceneBundleFileName;
        public string AssetBundleFileName;
        public string InitialScenePath;
        public bool UseTranslatedSceneBootstrap;
        public string[] SupportBundleFileNames = Array.Empty<string>();
        public LinkedAddressableRuntimeEntry[] Entries =
            Array.Empty<LinkedAddressableRuntimeEntry>();

        /// <summary>
        /// Locate the bundles belonging to a player's Addressables catalog.
        /// </summary>
        /// <param name="sourceRoot">The directory containing the catalog and settings.</param>
        /// <returns>The matching platform directory for this source.</returns>
        public static string ResolveBundleDirectory(string sourceRoot)
        {
            const string PLATFORM = "StandaloneWindows64";
            string conventional = Path.Combine(sourceRoot, PLATFORM);
            var metadata = new DirectoryInfo(sourceRoot);
            DirectoryInfo data = metadata.Parent?.Parent;
            if (data?.Parent == null || !data.Name.EndsWith("_Data", StringComparison.OrdinalIgnoreCase) ||
                !metadata.Parent.Name.Equals("StreamingAssets", StringComparison.OrdinalIgnoreCase) ||
                !metadata.Name.Equals("aa", StringComparison.OrdinalIgnoreCase))
                return conventional;

            // Source players ship the same catalog twice. Older installs can have a separate Redux
            // catalog, in which case its bundles do not belong to the selected Unity catalog.
            string redux = Path.Combine(data.Parent.FullName, "Redux", "Addressables", PLATFORM);
            string unityHash = Path.Combine(sourceRoot, "catalog.hash");
            string reduxHash = Path.Combine(redux, "catalog.hash");
            if (!File.Exists(unityHash) || !File.Exists(reduxHash))
                return conventional;

            string hash = File.ReadAllText(unityHash).Trim();
            return hash.Length > 0 && hash == File.ReadAllText(reduxHash).Trim() ? redux : conventional;
        }
    }

    [Serializable]
    public sealed class LinkedAddressableRuntimeEntry
    {
        public LinkedAddressableDescriptor Descriptor;
    }
}
