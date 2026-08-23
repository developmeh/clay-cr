// layout_probe.c — ask the C compiler what Clay's structs actually look like.
//
// ADR-0001 item 7 says every struct crossing the FFI boundary has its size and
// offsets asserted against the C side. Hand-writing those assertions in the
// spec would just move the transcription risk from src/clay_cr/lib_clay.cr into
// spec/struct_layout_spec.cr, where a typo makes a real mismatch *pass*. So the
// numbers come from here, and tools/gen_layout_spec.sh turns them into Crystal.
//
// Output is tab-separated, one record per line, for a shell script to read:
//
//   META    <key>          <value>
//   ENUM    <c_name>       <sizeof>  <alignof>
//   STRUCT  <c_name>       <sizeof>  <alignof>
//   UNION   <c_name>       <sizeof>  <alignof>
//   FIELD   <c_name>       <c_field> <offsetof>  <sizeof field>
//
// FIELD lines always follow the STRUCT/UNION line they belong to.
//
// Build and run:  cc -std=c99 -o layout_probe ext/layout_probe.c && ./layout_probe

#define CLAY_IMPLEMENTATION
#include "clay.h"

#include <stddef.h>
#include <stdio.h>

#if defined(__GNUC__) || defined(__clang__)
#define PROBE_ALIGNOF(t) ((unsigned long)__alignof__(t))
#else
// C99-portable fallback: the offset of t inside {char; t} is t's alignment.
#define PROBE_ALIGNOF(t) ((unsigned long)offsetof(struct { char probe_c_; t probe_x_; }, probe_x_))
#endif

#define META(k, v)   printf("META\t%s\t%s\n", (k), (v))
#define METAU(k, v)  printf("META\t%s\t%lu\n", (k), (unsigned long)(v))

#define KIND(kind, T) \
    printf("%s\t%s\t%lu\t%lu\n", (kind), #T, (unsigned long)sizeof(T), PROBE_ALIGNOF(T))

#define STRUCT(T) KIND("STRUCT", T)
#define UNION(T)  KIND("UNION", T)
#define ENUM(T)   KIND("ENUM", T)

// sizeof(((T *)0)->f) needs no object and works for bitfield-free members.
#define FIELD(T, f)                                       \
    printf("FIELD\t%s\t%s\t%lu\t%lu\n", #T, #f,           \
           (unsigned long)offsetof(T, f),                 \
           (unsigned long)sizeof(((T *)0)->f))

int main(void) {
    // Proof that CLAY_IMPLEMENTATION actually compiled and linked, and a number
    // the Crystal side can call back for. The contract pins this at 6133248.
    METAU("clay_min_memory_size", Clay_MinMemorySize());
    METAU("pointer_size", sizeof(void *));
    METAU("size_t_size", sizeof(size_t));

    // -- Packed enums ------------------------------------------------------
    // CLAY_PACKED_ENUM is `enum __attribute__((__packed__))`, so every one of
    // these is 1 byte. A Crystal `enum` inside `lib` defaults to Int32; if the
    // binding forgets `: UInt8` these assertions are what says so, loudly,
    // instead of every containing struct silently growing.
    ENUM(Clay_LayoutDirection);
    ENUM(Clay_LayoutAlignmentX);
    ENUM(Clay_LayoutAlignmentY);
    ENUM(Clay__SizingType);
    ENUM(Clay_TextElementConfigWrapMode);
    ENUM(Clay_TextAlignment);
    ENUM(Clay_FloatingAttachPointType);
    ENUM(Clay_PointerCaptureMode);
    ENUM(Clay_FloatingAttachToElement);
    ENUM(Clay_FloatingClipToElement);
    ENUM(Clay_RenderCommandType);
    ENUM(Clay_PointerDataInteractionState);
    ENUM(Clay_ErrorType);

    // -- Utility structs ---------------------------------------------------
    STRUCT(Clay_String);
    FIELD(Clay_String, isStaticallyAllocated);
    FIELD(Clay_String, length);
    FIELD(Clay_String, chars);

    STRUCT(Clay_StringSlice);
    FIELD(Clay_StringSlice, length);
    FIELD(Clay_StringSlice, chars);
    FIELD(Clay_StringSlice, baseChars);

    STRUCT(Clay_Arena);
    FIELD(Clay_Arena, nextAllocation);
    FIELD(Clay_Arena, capacity);
    FIELD(Clay_Arena, memory);

    STRUCT(Clay_Dimensions);
    FIELD(Clay_Dimensions, width);
    FIELD(Clay_Dimensions, height);

    STRUCT(Clay_Vector2);
    FIELD(Clay_Vector2, x);
    FIELD(Clay_Vector2, y);

    STRUCT(Clay_Color);
    FIELD(Clay_Color, r);
    FIELD(Clay_Color, g);
    FIELD(Clay_Color, b);
    FIELD(Clay_Color, a);

    STRUCT(Clay_BoundingBox);
    FIELD(Clay_BoundingBox, x);
    FIELD(Clay_BoundingBox, y);
    FIELD(Clay_BoundingBox, width);
    FIELD(Clay_BoundingBox, height);

    STRUCT(Clay_ElementId);
    FIELD(Clay_ElementId, id);
    FIELD(Clay_ElementId, offset);
    FIELD(Clay_ElementId, baseId);
    FIELD(Clay_ElementId, stringId);

    STRUCT(Clay_ElementIdArray);
    FIELD(Clay_ElementIdArray, capacity);
    FIELD(Clay_ElementIdArray, length);
    FIELD(Clay_ElementIdArray, internalArray);

    STRUCT(Clay_CornerRadius);
    FIELD(Clay_CornerRadius, topLeft);
    FIELD(Clay_CornerRadius, topRight);
    FIELD(Clay_CornerRadius, bottomLeft);
    FIELD(Clay_CornerRadius, bottomRight);

    // -- Layout ------------------------------------------------------------
    STRUCT(Clay_ChildAlignment);
    FIELD(Clay_ChildAlignment, x);
    FIELD(Clay_ChildAlignment, y);

    STRUCT(Clay_SizingMinMax);
    FIELD(Clay_SizingMinMax, min);
    FIELD(Clay_SizingMinMax, max);

    // .size is an *anonymous union type* with a member name. The Crystal side
    // has to declare a named union for it, which is why its offset is asserted
    // separately from Clay_SizingAxis's own size.
    STRUCT(Clay_SizingAxis);
    FIELD(Clay_SizingAxis, size);
    FIELD(Clay_SizingAxis, type);

    STRUCT(Clay_Sizing);
    FIELD(Clay_Sizing, width);
    FIELD(Clay_Sizing, height);

    STRUCT(Clay_Padding);
    FIELD(Clay_Padding, left);
    FIELD(Clay_Padding, right);
    FIELD(Clay_Padding, top);
    FIELD(Clay_Padding, bottom);

    STRUCT(Clay_LayoutConfig);
    FIELD(Clay_LayoutConfig, sizing);
    FIELD(Clay_LayoutConfig, padding);
    FIELD(Clay_LayoutConfig, childGap);
    FIELD(Clay_LayoutConfig, childAlignment);
    FIELD(Clay_LayoutConfig, layoutDirection);

    // -- Element configs ---------------------------------------------------
    STRUCT(Clay_TextElementConfig);
    FIELD(Clay_TextElementConfig, userData);
    FIELD(Clay_TextElementConfig, textColor);
    FIELD(Clay_TextElementConfig, fontId);
    FIELD(Clay_TextElementConfig, fontSize);
    FIELD(Clay_TextElementConfig, letterSpacing);
    FIELD(Clay_TextElementConfig, lineHeight);
    FIELD(Clay_TextElementConfig, wrapMode);
    FIELD(Clay_TextElementConfig, textAlignment);

    STRUCT(Clay_AspectRatioElementConfig);
    FIELD(Clay_AspectRatioElementConfig, aspectRatio);

    STRUCT(Clay_ImageElementConfig);
    FIELD(Clay_ImageElementConfig, imageData);

    STRUCT(Clay_FloatingAttachPoints);
    FIELD(Clay_FloatingAttachPoints, element);
    FIELD(Clay_FloatingAttachPoints, parent);

    STRUCT(Clay_FloatingElementConfig);
    FIELD(Clay_FloatingElementConfig, offset);
    FIELD(Clay_FloatingElementConfig, expand);
    FIELD(Clay_FloatingElementConfig, parentId);
    FIELD(Clay_FloatingElementConfig, zIndex);
    FIELD(Clay_FloatingElementConfig, attachPoints);
    FIELD(Clay_FloatingElementConfig, pointerCaptureMode);
    FIELD(Clay_FloatingElementConfig, attachTo);
    FIELD(Clay_FloatingElementConfig, clipTo);

    STRUCT(Clay_CustomElementConfig);
    FIELD(Clay_CustomElementConfig, customData);

    STRUCT(Clay_ClipElementConfig);
    FIELD(Clay_ClipElementConfig, horizontal);
    FIELD(Clay_ClipElementConfig, vertical);
    FIELD(Clay_ClipElementConfig, childOffset);

    STRUCT(Clay_BorderWidth);
    FIELD(Clay_BorderWidth, left);
    FIELD(Clay_BorderWidth, right);
    FIELD(Clay_BorderWidth, top);
    FIELD(Clay_BorderWidth, bottom);
    FIELD(Clay_BorderWidth, betweenChildren);

    STRUCT(Clay_BorderElementConfig);
    FIELD(Clay_BorderElementConfig, color);
    FIELD(Clay_BorderElementConfig, width);

    // -- Render command payloads -------------------------------------------
    STRUCT(Clay_TextRenderData);
    FIELD(Clay_TextRenderData, stringContents);
    FIELD(Clay_TextRenderData, textColor);
    FIELD(Clay_TextRenderData, fontId);
    FIELD(Clay_TextRenderData, fontSize);
    FIELD(Clay_TextRenderData, letterSpacing);
    FIELD(Clay_TextRenderData, lineHeight);

    STRUCT(Clay_RectangleRenderData);
    FIELD(Clay_RectangleRenderData, backgroundColor);
    FIELD(Clay_RectangleRenderData, cornerRadius);

    STRUCT(Clay_ImageRenderData);
    FIELD(Clay_ImageRenderData, backgroundColor);
    FIELD(Clay_ImageRenderData, cornerRadius);
    FIELD(Clay_ImageRenderData, imageData);

    STRUCT(Clay_CustomRenderData);
    FIELD(Clay_CustomRenderData, backgroundColor);
    FIELD(Clay_CustomRenderData, cornerRadius);
    FIELD(Clay_CustomRenderData, customData);

    STRUCT(Clay_ClipRenderData);
    FIELD(Clay_ClipRenderData, horizontal);
    FIELD(Clay_ClipRenderData, vertical);

    STRUCT(Clay_BorderRenderData);
    FIELD(Clay_BorderRenderData, color);
    FIELD(Clay_BorderRenderData, cornerRadius);
    FIELD(Clay_BorderRenderData, width);

    // ADR-0001 item 8: every arm starts at 0, and the union is as large as its
    // largest arm. Asserting each arm's name keeps a Crystal `union` that is
    // missing an arm from compiling.
    UNION(Clay_RenderData);
    FIELD(Clay_RenderData, rectangle);
    FIELD(Clay_RenderData, text);
    FIELD(Clay_RenderData, image);
    FIELD(Clay_RenderData, custom);
    FIELD(Clay_RenderData, border);
    FIELD(Clay_RenderData, clip);

    // -- The boundary structs ADR-0001 names -------------------------------
    STRUCT(Clay_RenderCommand);
    FIELD(Clay_RenderCommand, boundingBox);
    FIELD(Clay_RenderCommand, renderData);
    FIELD(Clay_RenderCommand, userData);
    FIELD(Clay_RenderCommand, id);
    FIELD(Clay_RenderCommand, zIndex);
    FIELD(Clay_RenderCommand, commandType);

    STRUCT(Clay_RenderCommandArray);
    FIELD(Clay_RenderCommandArray, capacity);
    FIELD(Clay_RenderCommandArray, length);
    FIELD(Clay_RenderCommandArray, internalArray);

    // Clay_ScrollContainerData and Clay_ElementData are deliberately absent.
    // ADR-0001's "Deferred, deliberately" defers pointer state and scroll
    // containers, so the binding does not declare Clay_GetScrollContainerData
    // or Clay_GetElementData, and asserting the layout of a struct no Crystal
    // type mirrors asserts nothing. Add them here when the binding grows them
    // — the probe is the place that decides what "crosses the boundary" means.

    STRUCT(Clay_PointerData);
    FIELD(Clay_PointerData, position);
    FIELD(Clay_PointerData, state);

    // The one ADR-0001 item 7 flags first, and the largest in the binding.
    STRUCT(Clay_ElementDeclaration);
    FIELD(Clay_ElementDeclaration, id);
    FIELD(Clay_ElementDeclaration, layout);
    FIELD(Clay_ElementDeclaration, backgroundColor);
    FIELD(Clay_ElementDeclaration, cornerRadius);
    FIELD(Clay_ElementDeclaration, aspectRatio);
    FIELD(Clay_ElementDeclaration, image);
    FIELD(Clay_ElementDeclaration, floating);
    FIELD(Clay_ElementDeclaration, custom);
    FIELD(Clay_ElementDeclaration, clip);
    FIELD(Clay_ElementDeclaration, border);
    FIELD(Clay_ElementDeclaration, userData);

    // -- Errors ------------------------------------------------------------
    STRUCT(Clay_ErrorData);
    FIELD(Clay_ErrorData, errorType);
    FIELD(Clay_ErrorData, errorText);
    FIELD(Clay_ErrorData, userData);

    STRUCT(Clay_ErrorHandler);
    FIELD(Clay_ErrorHandler, errorHandlerFunction);
    FIELD(Clay_ErrorHandler, userData);

    return 0;
}
