# Field notes

A short notebook for a walking trail. Use the contents sidebar to jump between sections. Zoom in on the trail profile or route diagram to inspect it.

## Trail profile

![An illustrated trail climbing to a lookout and descending into a valley](Assets/Trail%20profile.svg)

## Routes

```mermaid
flowchart TD
    Start[Trailhead] --> Fork{Choose a route}
    Fork -->|Ridge| View[Lookout]
    Fork -->|Valley| Stream[Stream]
    View --> Camp[Camp]
    Stream --> Camp
```

### Equipment

| Item | Purpose |
| --- | --- |
| Map | Find either route |
| Torch | Read the signs at dusk |

> Leave a copy of the route with someone before you start.

## Notes

- **Ridge** offers the clearest view.
- **Valley** follows the stream.

### Equipment

1. Check the map.
2. Pack water.

- [x] Download the offline map.
- [ ] Check the weather at the lookout.

```swift
// Allow time for the climb to the lookout.
let route = "Ridge"
let walkingMinutes = 90
```
