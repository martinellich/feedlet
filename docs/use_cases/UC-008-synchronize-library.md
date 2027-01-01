# Use Case: Synchronize Library

## Overview

**Use Case ID:** UC-008  
**Use Case Name:** Synchronize Library  
**Primary Actor:** Reader  
**Secondary Actors:** iCloud  
**Goal:** Find the same subscriptions, read articles, and starred articles on every device, so the Reader can continue on the iPhone where they stopped on the Mac  
**Trigger:** The Reader changes a subscription, a read state, or a star on one of their devices  
**Status:** Draft  

## Preconditions

- The app is installed on at least two devices of the Reader

## Main Success Scenario

1. Reader subscribes to a feed, unsubscribes from one, or changes the read state or the star of an article on one device.
2. System applies the change to the library of this device.
3. System sends the change to iCloud (BR-001).
4. iCloud informs the Reader's other devices of the change.
5. System retrieves the change on each of the other devices (BR-006).
6. System joins the change with the library of the other device (BR-002, BR-003).
7. System saves the library of the other device and updates the subscription list, the article list, and the unread counts.

## Alternative Flows

### A1: iCloud Not Available

**Trigger:** The device has no network connection, or no iCloud account is signed in or allowed for the app (step 3)  
**Flow:**

1. System keeps the change in the library of this device without telling the Reader.
2. System sends the change once iCloud is available again.
3. Use case continues at step 4.

### A2: Article Not Yet Loaded

**Trigger:** The change concerns an article the other device has not loaded from its feed yet (step 6)  
**Flow:**

1. System keeps the read and starred state for the article (BR-007).
2. Use case continues at step 7.

### A3: Feed Unsubscribed on Another Device

**Trigger:** The change is an unsubscribe (step 6)  
**Flow:**

1. System removes the feed and its articles from the library (BR-005).
2. When the feed's article list was displayed, System displays the Unread list instead.
3. Use case continues at step 7.

### A4: Feed Subscribed on Another Device

**Trigger:** The change is a new subscription (step 6)  
**Flow:**

1. System adds the feed to the subscription list.
2. System refreshes the feeds to load its articles (UC-003); on iPhone and iPad not before the app is in the foreground.
3. Use case continues at step 7.

### A5: Changed on Both Devices

**Trigger:** The same subscription, read state, or star was changed on this device too (step 6)  
**Flow:**

1. System keeps the later change (BR-002).
2. Use case continues at step 7.

## Postconditions

### Success Postconditions

- Every device holds the same subscriptions
- An article has the same read and starred state on every device that holds it

### Failure Postconditions

- The library of each device stays usable and keeps the changes made on it
- A change that was not sent is kept and sent later

## Business Rules

### BR-001: What Is Synchronized

Subscriptions (address, title, website) and the read and starred states of articles are synchronized. Articles are not: each device loads them from the Feed Publisher. A starred article that already left its feed is therefore missing on a device that never loaded it. The problem and the version of a feed's last refresh stay on the device.

### BR-002: The Latest Change Wins

When devices changed the same thing, the latest change counts, separately for the subscription, the read state, and the star of an article. Of two changes from the same moment, subscribed, read, and starred win.

### BR-003: Same Feed, Same Article

Two subscriptions are the same feed when their feed addresses are equal (UC-001 BR-002). Two articles are the same when they belong to the same feed and have the same identity within it (UC-003 BR-004).

### BR-004: Joining Existing Libraries

When a library that existed before is synchronized for the first time, it is joined with the one in iCloud: every feed of both stays subscribed, and an article read or starred in one of them is read or starred in both. An unsubscribe already made on a synchronized device also applies to the joining library.

### BR-005: Unsubscribe Applies Everywhere

A feed unsubscribed on one device is removed with all its articles, starred ones included, from every device (UC-002 BR-001), also from a device that was offline at the time. Subscribing to it again brings it back with unread articles.

### BR-006: When Changes Are Exchanged

Changes are sent and retrieved without an action of the Reader, usually within seconds; the operating system may delay them. Every refresh (UC-003 BR-001) also retrieves changes at once.

### BR-007: State Arrives Before the Article

A new article for which a read or starred state was already retrieved is added with that state instead of as unread.

### BR-008: Changing the iCloud Account

When the Reader signs out of iCloud, the library stays on the device. When another account is signed in, the library is joined with the one of that account (BR-004); unsubscribes made with the former account are not carried over.
