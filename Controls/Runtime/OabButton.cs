using System;
using Unity.Properties;
using UnityEngine;
using UnityEngine.UIElements;

namespace UitkForKsp2.Controls
{
    /// <summary>
    /// A button with the pixel frame used by the exported KSP2 interface buttons.
    /// </summary>
    [UxmlElement]
    public partial class OabButton : Button
    {
        private readonly VisualElement _innerContainer;
        private readonly VisualElement _innerFillContainer;
        private readonly VisualElement _icon;
        private readonly Label _textLabel;
        private Sprite _iconSprite;

        /// <inheritdoc />
        public override string text
        {
            get => _textLabel != null ? _textLabel.text : base.text;
            set
            {
                if (_textLabel != null)
                {
                    _textLabel.text = value;
                }
                else
                {
                    base.text = value;
                }
            }
        }

        /// <summary>
        /// Gets or sets the optional icon displayed beside the button text.
        /// </summary>
        [CreateProperty]
        [UxmlAttribute("icon-sprite")]
        public Sprite IconSprite
        {
            get => _iconSprite;
            set
            {
                _iconSprite = value;
                _icon.style.display = _iconSprite != null ? DisplayStyle.Flex : DisplayStyle.None;
                _icon.style.backgroundImage = _iconSprite != null
                    ? new StyleBackground(_iconSprite)
                    : StyleKeyword.Null;
            }
        }

        /// <inheritdoc />
        public override VisualElement contentContainer => _innerContainer;

        /// <summary>
        /// Initializes an OabButton.
        /// </summary>
        public OabButton()
        {
            _innerFillContainer = CreateVisualElement("oab-button__fill");
            _innerContainer = CreateVisualElement("oab-button__inner");
            _icon = CreateVisualElement("oab-button__icon");
            _icon.style.display = DisplayStyle.None;
            _textLabel = CreateTextLabel();
            BuildVisualTree();
        }

        /// <summary>
        /// Initializes an OabButton with a click callback.
        /// </summary>
        /// <param name="clickEvent">The callback invoked when the button is clicked.</param>
        public OabButton(Action clickEvent) : this()
        {
            if (clickEvent != null)
            {
                clicked += clickEvent;
            }
        }

        private static VisualElement CreateVisualElement(string className)
        {
            var container = new VisualElement();
            container.AddToClassList(className);
            return container;
        }

        /// <summary>
        /// Creates the default Label (for text) and assigns a USS class/name.
        /// </summary>
        private static Label CreateTextLabel()
        {
            var label = new Label();
            label.AddToClassList("oab-button__label");
            return label;
        }

        private void BuildVisualTree()
        {
            Clear();
            AddToClassList("oab-button");
            hierarchy.Add(_innerFillContainer);
            hierarchy.Add(_innerContainer);
            _innerContainer.Add(_icon);
            _innerContainer.Add(_textLabel);
        }
    }
}
