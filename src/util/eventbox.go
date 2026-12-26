package util

import "sync"

// EventType is the type for fzf events
type EventType int

// Events is a type that associates EventType to any data
type Events map[EventType]any

// EventBox is used for coordinating events
type EventBox struct {
	events Events
	mutex  sync.Mutex
	cond   *sync.Cond
	ignore map[EventType]bool
}

// NewEventBox returns a new EventBox
func NewEventBox() *EventBox {
	b := &EventBox{
		events: make(Events),
		ignore: make(map[EventType]bool)}
	b.cond = sync.NewCond(&b.mutex)
	return b
}

// Wait blocks the goroutine until signaled
func (b *EventBox) Wait(callback func(*Events)) {
	b.mutex.Lock()

	if len(b.events) == 0 {
		b.cond.Wait()
	}

	callback(&b.events)
	b.mutex.Unlock()
}

// Set turns on the event type on the box
func (b *EventBox) Set(event EventType, value any) {
	b.mutex.Lock()
	b.set(event, value)
	b.mutex.Unlock()
}

// Update replaces a pending event atomically. The callback runs under the
// event lock and receives nil when there is no pending value.
func (b *EventBox) Update(event EventType, update func(any) any) {
	b.mutex.Lock()
	b.set(event, update(b.events[event]))
	b.mutex.Unlock()
}

// TrySet skips an optional update if the event box is busy.
func (b *EventBox) TrySet(event EventType, value any) bool {
	if !b.mutex.TryLock() {
		return false
	}
	b.set(event, value)
	b.mutex.Unlock()
	return true
}

func (b *EventBox) set(event EventType, value any) {
	b.events[event] = value
	if _, found := b.ignore[event]; !found {
		b.cond.Broadcast()
	}
}

// Clear clears the events
// Unsynchronized; should be called within Wait routine
func (events *Events) Clear() {
	for event := range *events {
		delete(*events, event)
	}
}

// Peek peeks at the event box if the given event is set
func (b *EventBox) Peek(event EventType) bool {
	b.mutex.Lock()
	_, ok := b.events[event]
	b.mutex.Unlock()
	return ok
}

// Watch deletes the events from the ignore list
func (b *EventBox) Watch(events ...EventType) {
	b.mutex.Lock()
	for _, event := range events {
		delete(b.ignore, event)
	}
	b.mutex.Unlock()
}

// Unwatch adds the events to the ignore list
func (b *EventBox) Unwatch(events ...EventType) {
	b.mutex.Lock()
	for _, event := range events {
		b.ignore[event] = true
	}
	b.mutex.Unlock()
}

// WaitFor blocks the execution until the event is received
func (b *EventBox) WaitFor(event EventType) {
	looping := true
	for looping {
		b.Wait(func(events *Events) {
			for evt := range *events {
				switch evt {
				case event:
					looping = false
					return
				}
			}
		})
	}
}
