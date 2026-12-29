using System;
using Unity.Properties;
using UnityEngine;
using UnityEngine.UIElements;

namespace UitkForKsp2.Controls
{
    /// <summary>
    /// A button with the layered bracket frame used by exported KSP2 interface buttons.
    /// </summary>
    [UxmlElement]
    public partial class BracketButton : Button
    {
        private readonly VisualElement _fill;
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
                _icon.style.backgroundImage = _iconSprite != null
                    ? new StyleBackground(_iconSprite)
                    : StyleKeyword.Null;
            }
        }

        /// <summary>
        /// Gets the visual element that receives added child elements.
        /// </summary>
        public override VisualElement contentContainer => _content;

        /// <summary>
        /// Initializes a BracketButton.
        /// </summary>
        public BracketButton()
        {
            _fill = new VisualElement { name = "fill" };
            _fill.AddToClassList("bracket-button__fill");

            var border = new VisualElement { name = "border" };
            border.AddToClassList("bracket-button__border");

            var bottomBorder = new VisualElement { name = "bottom-border" };
            bottomBorder.AddToClassList("bracket-button__bottom-border");
            border.Add(bottomBorder);

            var bracket = new VisualElement { name = "bracket" };
            bracket.AddToClassList("bracket-button__bracket");

            _fill.Add(border);
            _fill.Add(bracket);

            _content = new VisualElement { name = "content" };
            _content.AddToClassList("bracket-button__content");

            _icon = new VisualElement { name = "icon" };
            _icon.AddToClassList("bracket-button__icon");
            _icon.style.display = DisplayStyle.None;

            _label = new Label { name = "label" };
            _label.AddToClassList("bracket-button__label");

            AddToClassList("bracket-button");
            hierarchy.Add(_fill);
            hierarchy.Add(_content);
            _content.Add(_icon);
            _content.Add(_label);
        }

        /// <summary>
        /// Initializes a BracketButton with a click callback.
        /// </summary>
        /// <param name="clickEvent">The callback invoked when the button is clicked.</param>
        public BracketButton(Action clickEvent) : this()
        {
            if (clickEvent != null)
            {
                clicked += clickEvent;
            }
        }

    }
}
