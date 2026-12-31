using System;
using System.Collections.Generic;
using UnityEditor;
using UnityEngine;
using UnityEngine.Serialization;

namespace Ksp2UnityTools.Editor
{
    public class KSP2UnityToolsSettings : ScriptableObject
    {
        public List<string> ignoredFiles = new();
        public string savedBuildPath = "";
        public string savedBuildMode = "Everything";
        public string savedModAddressablesPath = "";
        public string savedKsp2Path = "";
        public string[] gameLaunchArguments = { "-popupwindow" };

        // InitializeOnLoad runs before the first import. Touching the manager then caches a null
        // settings asset for the whole session, even when the project already has the file.
        [InitializeOnLoadMethod]
        private static void InitializeAfterImport() =>
            EditorApplication.delayCall += () => KSP2UnityToolsManager.Initialize();

        public void AddIgnoredFile(string file)
        {
            if (!ignoredFiles.Contains(file))
            {
                ignoredFiles.Add(file);
            }
        }

        public void RemoveIgnoredFile(string file)
        {
            if (ignoredFiles.Contains(file))
            {
                ignoredFiles.Remove(file);
            }
        }
    }
}