using System;
using Unity.Properties;
using UnityEngine;
using UnityEngine.UIElements;

namespace UitkForKsp2.Controls
{
    /// <summary>
    /// A button styled after the exported KSP2 dialog button.
    /// </summary>
    [UxmlElement]
    public partial class GenericButton : Button
    {
        private readonly VisualElement _content;
        private readonly VisualElement _icon;
        private readonly Label _label;
        private Sprite _iconSprite;

        /// <inheritdoc />
        public override string text
        {
            get => _label != null ? _label.text : base.text;
            set
            {
                if (_label != null)
                {
                    _label.text = value;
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
                if (_iconSprite != null)
                {
                    _icon.style.backgroundImage = new StyleBackground(_iconSprite);
                }
                else
                {
                    _icon.style.backgroundImage = StyleKeyword.Null;
                }
            }
        }

        /// <summary>
        /// Gets the visual element that receives added child elements.
        /// </summary>
        public override VisualElement contentContainer => _content;

        /// <summary>
        /// Initializes a GenericButton.
        /// </summary>
        public GenericButton()
        {
            _content = new VisualElement { name = "content" };
            _content.AddToClassList("generic-button__content");

            _icon = new VisualElement { name = "icon" };
            _icon.AddToClassList("generic-button__icon");
            _icon.style.display = DisplayStyle.None;

            _label = new Label { name = "label" };
            _label.AddToClassList("generic-button__label");

            AddToClassList("generic-button");
            hierarchy.Add(_content);
            _content.Add(_icon);
            _content.Add(_label);
        }

        /// <summary>
        /// Initializes a GenericButton with a click callback.
        /// </summary>
        /// <param name="clickEvent">The callback invoked when the button is clicked.</param>
        public GenericButton(Action clickEvent) : this()
        {
            if (clickEvent != null)
            {
                clicked += clickEvent;
            }
        }
    }
}
