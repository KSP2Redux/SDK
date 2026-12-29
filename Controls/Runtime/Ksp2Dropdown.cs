using UnityEngine;
using UnityEngine.UIElements;

namespace UitkForKsp2.Controls
{
    /// <summary>
    /// A KSP2-styled dropdown field. There literally is nothing more to say about this. It is that.
    /// </summary>
    [UxmlElement]
    public partial class Ksp2Dropdown : DropdownField
    {
        private const long FadeFrameDelayMs = 16;
        private const long FadeDurationMs = 180;
        private const float MenuMaxHeight = 550f;
        private const string SelectedItemClassName = "selected";
        private const string HighlightedItemClassName = "highlighted";
        private const string PressedClassName = "ksp2-dropdown--pressed";

        private readonly VisualElement _dropdownBorder;
        private readonly VisualElement _input;
        private readonly VisualElement _dropdownElement;
        private bool _isPointerDown;
        private bool _isPopupOpen;
        private VisualElement _popup;
        private ScrollView _popupScroll;
        private int _highlightedIndex;
        
        public Ksp2Dropdown()
        {
            AddToClassList("ksp2-dropdown");
            AddToClassList("ui-sound-close");
            _dropdownBorder = new VisualElement { name = "border", pickingMode = PickingMode.Ignore };
            _dropdownBorder.AddToClassList("ksp2-dropdown__border");
            _input = this.Q<VisualElement>(className: "unity-popup-field__input") ?? this;
            _input.Insert(0, _dropdownBorder);
            _input.style.backgroundColor = Color.clear;
            _dropdownElement = this.Q<Ksp2Dropdown>(className: "ksp2-dropdown") ?? this;
            textElement.AddToClassList("ksp2-dropdown__text");
            var arrows = this.Q<VisualElement>(className: "unity-base-popup-field__arrow");
            arrows?.AddToClassList("ksp2-dropdown__arrow");
            RegisterCallback<PointerDownEvent>(OnPointerDownCapture, TrickleDown.TrickleDown);
            RegisterCallback<PointerUpEvent>(OnPointerUpCapture, TrickleDown.TrickleDown);
            RegisterCallback<PointerCancelEvent>(_ => ClearPressed());
            RegisterCallback<PointerLeaveEvent>(_ => ClearPressed());
            RegisterCallback<DetachFromPanelEvent>(_ =>
            {
                ClearPressed();
                ClosePopup(false);
            });
            RegisterCallback<FocusOutEvent>(_ => ClosePopup());
            RegisterCallback<AttachToPanelEvent>(_ =>
            {
                if (index < 0 && choices.Count > 0)
                {
                    index = 0;
                }
            });
        }

        private void OnPointerDownCapture(PointerDownEvent evt)
        {
            if (evt.button != (int)MouseButton.LeftMouse)
                return;

            if (_isPopupOpen) 
            {
                ClosePopup();
                _isPointerDown = false;
            }
            else
            {
                AddToClassList(PressedClassName);
                _isPointerDown = true;
            }

            Focus();
            evt.StopPropagation();
        }

        private void ClearPressed()
        {
            _isPointerDown = false;
            RemoveFromClassList(PressedClassName);
        }

        private void OnPointerUpCapture(PointerUpEvent evt)
        {
            if (evt.button != (int)MouseButton.LeftMouse || !_isPointerDown)
                return;

            ClearPressed();
            evt.StopPropagation();

            if (!worldBound.Contains(evt.position))
                return;

            if (_isPopupOpen)
                return;

            ShowMenu();
        }

        private void ShowMenu()
        {
            ClosePopup(false);

            var root = panel?.visualTree;
            if (root == null)
                return;

            _popup = new VisualElement { name = "popup", userData = this };
            _popup.AddToClassList("unity-base-dropdown");
            _popup.AddToClassList("ksp2-dropdown-popup");
            _popup.style.position = Position.Absolute;
            _popup.style.opacity = 0f;

            var outer = new VisualElement { name = "container-outer" };
            outer.AddToClassList("unity-base-dropdown__container-outer");
            outer.style.width = Length.Percent(100);
            var inner = new ScrollView { name = "container-inner" };
            inner.AddToClassList("unity-base-dropdown__container-inner");
            inner.style.maxHeight = MenuMaxHeight;

            BuildItems(inner.contentContainer);
            _popupScroll = inner;
            outer.Add(inner);
            _popup.Add(outer);
            root.Add(_popup);
            _popup.BringToFront();

            PositionPopup();
            _popup.schedule.Execute(PositionPopup);

            root.RegisterCallback<PointerDownEvent>(OnOutsidePointerDown, TrickleDown.TrickleDown);

            _isPopupOpen = true;
            _popup.schedule.Execute(() => _popup.style.opacity = 1f).StartingIn(FadeFrameDelayMs);
        }

        private void PositionPopup()
        {
            var root = panel?.visualTree;
            if (_popup == null || root == null)
                return;
            
            var width = _input.resolvedStyle.width;
            var height = _input.resolvedStyle.height;
            if (float.IsNaN(width) || float.IsNaN(height))
            {
                width = _input.worldBound.width;
                height = _input.worldBound.height;
            }

            var topLeft = root.WorldToLocal(_input.worldBound.min);
            _popup.style.left = topLeft.x;
            _popup.style.top = topLeft.y + height;
            _popup.style.width = width;
        }

        private void BuildItems(VisualElement container)
        {
            _highlightedIndex = -1;
            for (var i = 0; i < choices.Count; i++)
            {
                var index = i;
                var choice = choices[i];
                var row = new VisualElement { name = "item" };
                row.AddToClassList("unity-base-dropdown__item");
                row.AddToClassList("ui-sound-button");
                row.EnableInClassList(SelectedItemClassName, string.Equals(choice, value));

                var content = new VisualElement { name = "item-content", pickingMode = PickingMode.Ignore };
                content.AddToClassList("unity-base-dropdown__item-content");
                var label = new Label(formatListItemCallback != null ? formatListItemCallback(choice) : choice)
                {
                    pickingMode = PickingMode.Ignore,
                };
                label.AddToClassList("unity-base-dropdown__label");
                content.Add(label);
                row.Add(content);

                row.RegisterCallback<PointerUpEvent>(evt =>
                {
                    evt.StopPropagation();
                    SelectIndex(index);
                });
                container.Add(row);
            }
        }

        private void OnOutsidePointerDown(PointerDownEvent evt)
        {
            if (_popup == null || _popup.worldBound.Contains(evt.position) ||
                evt.target as Ksp2Dropdown == _dropdownElement)
                return;

            ClosePopup();
        }

        private void SelectIndex(int index)
        {
            if (index < 0 || index >= choices.Count)
                return;

            value = choices[index];
            ClosePopup();
        }

        private void ClosePopup(bool animated = true)
        {
            var root = _popup?.parent;
            root?.UnregisterCallback<PointerDownEvent>(OnOutsidePointerDown, TrickleDown.TrickleDown);

            var popup = _popup;
            _popup = null;
            _popupScroll = null;
            _isPopupOpen = false;
            _highlightedIndex = -1;

            if (popup == null)
                return;

            if (!animated || popup.panel == null)
            {
                popup.RemoveFromHierarchy();
                return;
            }

            popup.style.opacity = 0f;
            popup.schedule.Execute(popup.RemoveFromHierarchy).StartingIn(FadeDurationMs);
        }
    }
}
