using System;
using Unity.Properties;
using UnityEngine;
using UnityEngine.UIElements;

namespace UitkForKsp2.Controls
{
    /// <summary>
    /// A button with the layered LED panel visual used by exported KSP2 interface buttons.
    /// </summary>
    [UxmlElement]
    public partial class LedButton : Button
    {
        private readonly VisualElement _backing;
        private readonly VisualElement _icon;
        private readonly VisualElement _iconArea;
        private readonly VisualElement _iconShade;
        private readonly VisualElement _physical;
        private readonly VisualElement _warning;
        private readonly VisualElement _warningFill;
        private readonly VisualElement _disabledOverlay;
        private readonly Label _label;
        private Sprite _iconSprite;
        private bool _isWarning;
        private bool _isSelected;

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
        /// Gets or sets the optional icon displayed on the LED button.
        /// </summary>
        [CreateProperty]
        [UxmlAttribute("icon-sprite")]
        public Sprite IconSprite
        {
            get => _iconSprite;
            set
            {
                _iconSprite = value;
                var background = _iconSprite != null
                    ? new StyleBackground(_iconSprite)
                    : StyleKeyword.Null;
                _icon.style.backgroundImage = background;
                _iconShade.style.backgroundImage = background;
                _iconArea.style.display = _iconSprite != null ? DisplayStyle.Flex : DisplayStyle.None;
            }
        }

        /// <summary>
        /// Gets or sets whether the warning mask and side tiles are visible.
        /// </summary>
        [CreateProperty]
        [UxmlAttribute("warning")]
        public bool Warning
        {
            get => _isWarning;
            set
            {
                _isWarning = value;
                _warningFill.style.display = value ? DisplayStyle.Flex : DisplayStyle.None;
            }
        }

        /// <summary>
        /// Gets or sets whether the LED button displays its selected image tint.
        /// </summary>
        [CreateProperty]
        [UxmlAttribute("selected")]
        public bool Selected
        {
            get => _isSelected;
            set
            {
                _isSelected = value;
                EnableInClassList("selected", value);
            }
        }

        /// <summary>
        /// Gets the visual element that receives added child elements.
        /// </summary>
        public override VisualElement contentContainer => _label;

        /// <summary>
        /// Initializes a LedButton.
        /// </summary>
        public LedButton()
        {
            _physical = new VisualElement { name = "physical" };
            _physical.AddToClassList("led-button__physical");

            _warning = new VisualElement { name = "warning" };
            _warning.AddToClassList("led-button__warning");
            _warningFill = new VisualElement { name = "warning-fill" };
            _warningFill.AddToClassList("led-button__warning-fill");
            var warningMask = new VisualElement { name = "warning-mask" };
            warningMask.AddToClassList("led-button__warning-mask");
            var warningLeft = new VisualElement { name = "warning-left" };
            warningLeft.AddToClassList("led-button__warning-tile");
            warningLeft.AddToClassList("left");
            var warningRight = new VisualElement { name = "warning-right" };
            warningRight.AddToClassList("led-button__warning-tile");
            warningRight.AddToClassList("right");
            warningMask.Add(warningLeft);
            warningMask.Add(warningRight);
            _warning.Add(_warningFill);
            _warning.Add(warningMask);

            var border = new VisualElement { name = "border" };
            border.AddToClassList("led-button__border");

            var pattern = new VisualElement { name = "pattern" };
            pattern.AddToClassList("led-button__pattern");

            _backing = new VisualElement { name = "backing" };
            _backing.AddToClassList("led-button__backing");

            _iconArea = new VisualElement { name = "icon-area" };
            _iconArea.AddToClassList("led-button__icon-area");
            _iconShade = new VisualElement { name = "icon-shade" };
            _iconShade.AddToClassList("led-button__icon-shade");
            _icon = new VisualElement { name = "icon" };
            _icon.AddToClassList("led-button__icon");
            _iconArea.Add(_iconShade);
            _iconArea.Add(_icon);

            _disabledOverlay = new VisualElement { name = "disabled-overlay" };
            _disabledOverlay.AddToClassList("led-button__disabled-overlay");

            _label = new Label { name = "label" };
            _label.AddToClassList("led-button__label");

            AddToClassList("led-button");
            hierarchy.Add(_physical);
            hierarchy.Add(_warning);
            hierarchy.Add(border);
            hierarchy.Add(pattern);
            hierarchy.Add(_backing);
            hierarchy.Add(_label);
            hierarchy.Add(_iconArea);
            hierarchy.Add(_disabledOverlay);
            _iconArea.style.display = DisplayStyle.None;
        }

        /// <summary>
        /// Initializes a LedButton with a click callback.
        /// </summary>
        /// <param name="clickEvent">The callback invoked when the button is clicked.</param>
        public LedButton(Action clickEvent) : this()
        {
            if (clickEvent != null)
            {
                clicked += clickEvent;
            }
        }
    }
}
