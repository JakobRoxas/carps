import { readFileSync } from 'node:fs';
import { after, before, beforeEach, test } from 'node:test';

import {
  assertFails,
  assertSucceeds,
  initializeTestEnvironment,
} from '@firebase/rules-unit-testing';
import {
  collection,
  deleteDoc,
  doc,
  getDoc,
  getDocs,
  increment,
  query,
  serverTimestamp,
  setDoc,
  updateDoc,
  where,
  writeBatch,
} from 'firebase/firestore';

const projectId = 'demo-carps';
let environment;

const profile = (id, overrides = {}) => ({
  id,
  displayName: `Member ${id}`,
  username: `member_${id}`,
  avatarAsset: null,
  bio: '',
  area: null,
  interests: [],
  followingIds: [],
  hostingEnabled: false,
  builderName: null,
  builderAbout: null,
  isAdmin: false,
  termsAccepted: true,
  primaryRole: 'attendee',
  profileComplete: true,
  discoveryDone: true,
  contactDiscoveryOptIn: false,
  ...overrides,
});

const event = (id, hostId, visibility = 'private') => ({
  id,
  hostId,
  coHostIds: [],
  title: 'Community session',
  description: '',
  topic: 'Running & Fitness',
  venue: 'Park',
  area: 'Makati',
  start: new Date('2030-01-02T10:00:00Z'),
  end: new Date('2030-01-02T12:00:00Z'),
  visibility,
  coverAsset: null,
  capacity: null,
  featuredOnProfile: false,
  status: 'published',
  notices: [],
  seriesLabel: null,
});

before(async () => {
  environment = await initializeTestEnvironment({
    projectId,
    firestore: {
      rules: readFileSync('../../firestore.rules', 'utf8'),
    },
  });
});

after(async () => {
  await environment.cleanup();
});

beforeEach(async () => {
  await environment.clearFirestore();
});

test('profiles are public but members cannot set their admin permission', async () => {
  const memberDb = environment.authenticatedContext('member1').firestore();
  const otherDb = environment.authenticatedContext('member2').firestore();
  const ownProfile = doc(memberDb, 'profiles/member1');

  const creation = writeBatch(memberDb);
  creation.set(ownProfile, profile('member1'));
  creation.set(doc(memberDb, 'usernames/member_member1'), {
    userId: 'member1',
  });
  await assertSucceeds(creation.commit());
  await assertSucceeds(getDoc(doc(otherDb, 'profiles/member1')));
  await assertFails(
    updateDoc(ownProfile, {
      isAdmin: true,
    }),
  );
  await assertFails(
    setDoc(doc(memberDb, 'profiles/member3'), profile('member3')),
  );
  await assertFails(
    setDoc(ownProfile, {
      ...profile('member1'),
      email: 'private@example.com',
    }),
  );
});

test('private events require team membership or an invitation', async () => {
  await environment.withSecurityRulesDisabled(async (context) => {
    const adminDb = context.firestore();
    await setDoc(
      doc(adminDb, 'profiles/host1'),
      profile('host1', { hostingEnabled: true }),
    );
    await setDoc(doc(adminDb, 'profiles/guest1'), profile('guest1'));
    await setDoc(doc(adminDb, 'events/private1'), event('private1', 'host1'));
  });

  const guestDb = environment.authenticatedContext('guest1').firestore();
  const hostDb = environment.authenticatedContext('host1').firestore();
  const outsiderDb = environment.authenticatedContext('outsider1').firestore();

  await assertFails(getDoc(doc(outsiderDb, 'events/private1')));

  const batch = writeBatch(hostDb);
  batch.set(doc(hostDb, 'invitations/invite1'), {
    id: 'invite1',
    eventId: 'private1',
    inviteeId: 'guest1',
    invitedById: 'host1',
    kind: 'guest',
    status: 'sent',
    createdAt: new Date(),
  });
  batch.set(doc(hostDb, 'eventAccess/private1_guest1'), {
    eventId: 'private1',
    userId: 'guest1',
    invitationId: 'invite1',
  });
  await assertSucceeds(batch.commit());
  await assertSucceeds(getDoc(doc(guestDb, 'events/private1')));
  await assertSucceeds(
    getDocs(
      query(
        collection(hostDb, 'invitations'),
        where('eventId', '==', 'private1'),
      ),
    ),
  );

  const accessQuery = query(
    collection(guestDb, 'eventAccess'),
    where('userId', '==', 'guest1'),
  );
  await assertSucceeds(getDocs(accessQuery));
  await assertFails(getDocs(collection(outsiderDb, 'eventAccess')));
});

test('users can create pending registrations only as themselves', async () => {
  await environment.withSecurityRulesDisabled(async (context) => {
    const adminDb = context.firestore();
    await setDoc(doc(adminDb, 'events/public1'), event('public1', 'host1', 'public'));
  });

  const memberDb = environment.authenticatedContext('member1').firestore();
  await assertSucceeds(
    getDocs(
      query(
        collection(memberDb, 'events'),
        where('visibility', '==', 'public'),
      ),
    ),
  );
  const batch = writeBatch(memberDb);
  batch.set(doc(memberDb, 'registrations/reg_public1_member1'), {
    id: 'reg_public1_member1',
    eventId: 'public1',
    userId: 'member1',
    status: 'pending',
    requestedAt: new Date(),
    decidedAt: null,
    passId: null,
  });
  batch.set(doc(memberDb, 'registrationNotes/reg_public1_member1'), {
    registrationId: 'reg_public1_member1',
    eventId: 'public1',
    userId: 'member1',
    note: 'Please save me a seat.',
  });
  batch.set(doc(memberDb, 'eventAccess/public1_member1'), {
    eventId: 'public1',
    userId: 'member1',
    registrationId: 'reg_public1_member1',
  });
  await assertSucceeds(batch.commit());
  await assertSucceeds(
    setDoc(doc(memberDb, 'notifications/join_request_host1'), {
      id: 'join_request_host1',
      userId: 'host1',
      eventId: 'public1',
      kind: 'joinRequest',
      read: false,
    }),
  );
  await assertFails(
    setDoc(doc(memberDb, 'notifications/join_request_outsider'), {
      id: 'join_request_outsider',
      userId: 'outsider1',
      eventId: 'public1',
      kind: 'joinRequest',
      read: false,
    }),
  );
  // Registrants read their own registrations, never the event roster.
  await assertSucceeds(
    getDocs(
      query(
        collection(memberDb, 'registrations'),
        where('userId', '==', 'member1'),
      ),
    ),
  );
  await assertFails(
    getDocs(
      query(
        collection(memberDb, 'registrations'),
        where('eventId', '==', 'public1'),
      ),
    ),
  );
  const outsiderDb = environment.authenticatedContext('outsider1').firestore();
  await assertFails(
    getDoc(doc(outsiderDb, 'registrationNotes/reg_public1_member1')),
  );
  const hostDb = environment.authenticatedContext('host1').firestore();
  await assertSucceeds(
    getDoc(doc(hostDb, 'registrationNotes/reg_public1_member1')),
  );
  await assertSucceeds(
    getDocs(
      query(
        collection(hostDb, 'registrationNotes'),
        where('eventId', '==', 'public1'),
      ),
    ),
  );
  await assertSucceeds(
    setDoc(doc(hostDb, 'notifications/notice_pending'), {
      id: 'notice_pending',
      userId: 'member1',
      eventId: 'public1',
      kind: 'notice',
      read: false,
    }),
  );
  await assertFails(
    setDoc(doc(hostDb, 'notifications/reminder_pending'), {
      id: 'reminder_pending',
      userId: 'member1',
      eventId: 'public1',
      kind: 'reminder',
      read: false,
    }),
  );

  await assertFails(
    setDoc(doc(memberDb, 'registrations/reg_public1_other1'), {
      id: 'reg_public1_other1',
      eventId: 'public1',
      userId: 'other1',
      status: 'pending',
      requestedAt: new Date(),
      decidedAt: null,
      passId: null,
    }),
  );
});

test('host approval, pass issuance, and check-in must agree atomically', async () => {
  const pendingRegistration = {
    id: 'reg_public1_guest1',
    eventId: 'public1',
    userId: 'guest1',
    status: 'pending',
    requestedAt: new Date(),
    decidedAt: null,
    passId: null,
  };
  await environment.withSecurityRulesDisabled(async (context) => {
    const adminDb = context.firestore();
    await setDoc(
      doc(adminDb, 'profiles/host1'),
      profile('host1', { hostingEnabled: true }),
    );
    await setDoc(doc(adminDb, 'profiles/guest1'), profile('guest1'));
    await setDoc(
      doc(adminDb, 'events/public1'),
      event('public1', 'host1', 'public'),
    );
    await setDoc(
      doc(adminDb, 'registrations/reg_public1_guest1'),
      pendingRegistration,
    );
  });

  const hostDb = environment.authenticatedContext('host1').firestore();
  const approvedRegistration = {
    ...pendingRegistration,
    status: 'approved',
    decidedAt: new Date(),
    passId: 'pass1',
  };
  const batch = writeBatch(hostDb);
  batch.set(doc(hostDb, 'passes/pass1'), {
    id: 'pass1',
    token: 'CARPS-unique-token',
    eventId: 'public1',
    userId: 'guest1',
    registrationId: pendingRegistration.id,
    issuedAt: new Date(),
    revoked: false,
  });
  batch.set(
    doc(hostDb, 'registrations/reg_public1_guest1'),
    approvedRegistration,
  );
  batch.set(doc(hostDb, 'registrationNotes/reg_public1_guest1'), {
    registrationId: pendingRegistration.id,
    eventId: 'public1',
    userId: 'guest1',
    note: 'Please save me a seat.',
  });
  batch.set(doc(hostDb, 'eventAccess/public1_guest1'), {
    eventId: 'public1',
    userId: 'guest1',
    registrationId: pendingRegistration.id,
  });
  await assertSucceeds(batch.commit());

  await assertSucceeds(
    setDoc(doc(hostDb, 'attendance/public1_guest1'), {
      eventId: 'public1',
      userId: 'guest1',
      arrivedAt: new Date(),
      scannedById: 'host1',
      passId: 'pass1',
    }),
  );
});

test('admins can remove reported posts authored by other members', async () => {
  await environment.withSecurityRulesDisabled(async (context) => {
    const adminDb = context.firestore();
    await setDoc(
      doc(adminDb, 'profiles/admin1'),
      profile('admin1', { isAdmin: true }),
    );
    await setDoc(doc(adminDb, 'posts/post1'), {
      id: 'post1',
      eventId: 'public1',
      authorId: 'member1',
    });
  });

  const adminDb = environment.authenticatedContext('admin1').firestore();
  await assertSucceeds(deleteDoc(doc(adminDb, 'posts/post1')));
});

test('admins can hide events and remove comments without changing other post data', async () => {
  await environment.withSecurityRulesDisabled(async (context) => {
    const adminDb = context.firestore();
    await setDoc(
      doc(adminDb, 'profiles/admin1'),
      profile('admin1', { isAdmin: true }),
    );
    await setDoc(
      doc(adminDb, 'events/public1'),
      event('public1', 'host1', 'public'),
    );
    await setDoc(doc(adminDb, 'posts/post1'), {
      id: 'post1',
      eventId: 'public1',
      authorId: 'member1',
      body: 'A reportable post',
      taggedIds: [],
      likedByIds: [],
      comments: [
        { id: 'comment1', authorId: 'member1', body: 'A reply', createdAt: new Date() },
      ],
    });
  });

  const adminDb = environment.authenticatedContext('admin1').firestore();
  await assertSucceeds(
    updateDoc(doc(adminDb, 'posts/post1'), { comments: [] }),
  );
  await assertSucceeds(
    updateDoc(doc(adminDb, 'events/public1'), { status: 'removed' }),
  );

  const memberDb = environment.authenticatedContext('member1').firestore();
  await assertFails(
    updateDoc(doc(memberDb, 'events/public1'), { status: 'removed' }),
  );
});

test('admins can create verified attendance corrections only for approved guests', async () => {
  await environment.withSecurityRulesDisabled(async (context) => {
    const adminDb = context.firestore();
    await setDoc(
      doc(adminDb, 'profiles/admin1'),
      profile('admin1', { isAdmin: true }),
    );
    await setDoc(doc(adminDb, 'registrations/reg_public1_guest1'), {
      id: 'reg_public1_guest1',
      eventId: 'public1',
      userId: 'guest1',
      status: 'approved',
      requestedAt: new Date(),
      decidedAt: new Date(),
      passId: 'pass1',
    });
  });

  const adminDb = environment.authenticatedContext('admin1').firestore();
  await assertSucceeds(
    setDoc(doc(adminDb, 'attendance/public1_guest1'), {
      eventId: 'public1',
      userId: 'guest1',
      arrivedAt: new Date(),
      scannedById: 'host1',
      passId: 'pass1',
    }),
  );
  await assertFails(
    setDoc(doc(adminDb, 'attendance/public1_other'), {
      eventId: 'public1',
      userId: 'other',
      arrivedAt: new Date(),
      scannedById: 'host1',
      passId: 'unknown',
    }),
  );
});

test('public event rosters are limited to the registrant and the hosting team', async () => {
  const registration = (userId, status = 'approved') => ({
    id: `reg_public1_${userId}`,
    eventId: 'public1',
    userId,
    status,
    requestedAt: new Date(),
    decidedAt: null,
    passId: null,
  });
  await environment.withSecurityRulesDisabled(async (context) => {
    const adminDb = context.firestore();
    await setDoc(
      doc(adminDb, 'events/public1'),
      event('public1', 'host1', 'public'),
    );
    await setDoc(
      doc(adminDb, 'registrations/reg_public1_guest1'),
      registration('guest1'),
    );
    await setDoc(doc(adminDb, 'attendance/public1_guest1'), {
      eventId: 'public1',
      userId: 'guest1',
      arrivedAt: new Date(),
      scannedById: 'host1',
      passId: 'pass1',
    });
  });

  const guestDb = environment.authenticatedContext('guest1').firestore();
  const hostDb = environment.authenticatedContext('host1').firestore();
  const outsiderDb = environment.authenticatedContext('outsider1').firestore();

  await assertSucceeds(getDoc(doc(guestDb, 'registrations/reg_public1_guest1')));
  await assertSucceeds(getDoc(doc(hostDb, 'registrations/reg_public1_guest1')));
  await assertFails(getDoc(doc(outsiderDb, 'registrations/reg_public1_guest1')));
  await assertFails(
    getDocs(
      query(
        collection(outsiderDb, 'registrations'),
        where('eventId', '==', 'public1'),
      ),
    ),
  );
  await assertSucceeds(
    getDocs(
      query(
        collection(hostDb, 'registrations'),
        where('eventId', '==', 'public1'),
      ),
    ),
  );

  await assertSucceeds(getDoc(doc(guestDb, 'attendance/public1_guest1')));
  await assertSucceeds(getDoc(doc(hostDb, 'attendance/public1_guest1')));
  await assertFails(getDoc(doc(outsiderDb, 'attendance/public1_guest1')));
  await assertFails(
    getDocs(
      query(
        collection(outsiderDb, 'attendance'),
        where('eventId', '==', 'public1'),
      ),
    ),
  );
});

test('hosting registration reads are allowed after the event reaches Firestore', async () => {
  await environment.withSecurityRulesDisabled(async (context) => {
    const adminDb = context.firestore();
    await setDoc(doc(adminDb, 'profiles/host1'), profile('host1', {
      hostingEnabled: true,
    }));
    await setDoc(doc(adminDb, 'registrations/reg_new1_guest1'), {
      id: 'reg_new1_guest1',
      eventId: 'new1',
      userId: 'guest1',
      status: 'pending',
      requestedAt: new Date(),
      decidedAt: null,
      passId: null,
    });
  });

  const hostDb = environment.authenticatedContext('host1').firestore();
  const registrations = query(
    collection(hostDb, 'registrations'),
    where('eventId', '==', 'new1'),
  );
  await assertFails(getDocs(registrations));
  await assertSucceeds(
    setDoc(doc(hostDb, 'events/new1'), event('new1', 'host1', 'public')),
  );
  await assertSucceeds(getDocs(registrations));
});

test('checked-in attendees can see fellow attendees of the same event only', async () => {
  const arrival = (eventId, userId) => ({
    eventId,
    userId,
    arrivedAt: new Date(),
    scannedById: 'host1',
    passId: `pass_${eventId}_${userId}`,
  });
  await environment.withSecurityRulesDisabled(async (context) => {
    const adminDb = context.firestore();
    await setDoc(doc(adminDb, 'events/private1'), event('private1', 'host1'));
    await setDoc(doc(adminDb, 'events/private2'), event('private2', 'host1'));
    await setDoc(
      doc(adminDb, 'attendance/private1_guest1'),
      arrival('private1', 'guest1'),
    );
    await setDoc(
      doc(adminDb, 'attendance/private1_guest2'),
      arrival('private1', 'guest2'),
    );
    await setDoc(
      doc(adminDb, 'attendance/private2_guest3'),
      arrival('private2', 'guest3'),
    );
  });

  const guestDb = environment.authenticatedContext('guest1').firestore();
  const bookedDb = environment.authenticatedContext('booked1').firestore();

  await assertSucceeds(
    getDocs(
      query(
        collection(guestDb, 'attendance'),
        where('eventId', '==', 'private1'),
      ),
    ),
  );
  await assertSucceeds(getDoc(doc(guestDb, 'attendance/private1_guest2')));
  // Attending one event does not open another event's roster.
  await assertFails(getDoc(doc(guestDb, 'attendance/private2_guest3')));
  await assertFails(
    getDocs(
      query(
        collection(guestDb, 'attendance'),
        where('eventId', '==', 'private2'),
      ),
    ),
  );
  // Not checked in: no roster.
  await assertFails(
    getDocs(
      query(
        collection(bookedDb, 'attendance'),
        where('eventId', '==', 'private1'),
      ),
    ),
  );
});

test('event stats are name-free counts written by the team or by registrants', async () => {
  await environment.withSecurityRulesDisabled(async (context) => {
    const adminDb = context.firestore();
    await setDoc(
      doc(adminDb, 'events/public1'),
      event('public1', 'host1', 'public'),
    );
    await setDoc(doc(adminDb, 'events/private1'), event('private1', 'host1'));
    await setDoc(doc(adminDb, 'registrations/reg_public1_guest1'), {
      id: 'reg_public1_guest1',
      eventId: 'public1',
      userId: 'guest1',
      status: 'pending',
      requestedAt: new Date(),
      decidedAt: null,
      passId: null,
    });
    await setDoc(doc(adminDb, 'eventStats/private1'), {
      eventId: 'private1',
      going: 2,
      interestCounts: {},
      updatedAt: new Date(),
    });
  });

  const hostDb = environment.authenticatedContext('host1').firestore();
  const guestDb = environment.authenticatedContext('guest1').firestore();
  const outsiderDb = environment.authenticatedContext('outsider1').firestore();
  const unauthenticatedDb = environment.unauthenticatedContext().firestore();
  const publicStats = (db) => doc(db, 'eventStats/public1');

  // Hosting team writes a full recount.
  await assertSucceeds(
    setDoc(publicStats(hostDb), {
      eventId: 'public1',
      going: 3,
      interestCounts: { 'Running & Fitness': 4 },
      updatedAt: serverTimestamp(),
    }),
  );
  await assertFails(
    setDoc(publicStats(hostDb), {
      eventId: 'public1',
      going: 3,
      interestCounts: {},
      names: ['guest1'],
      updatedAt: serverTimestamp(),
    }),
  );
  await assertFails(
    setDoc(publicStats(hostDb), {
      eventId: 'other',
      going: 3,
      interestCounts: {},
      updatedAt: serverTimestamp(),
    }),
  );
  await assertFails(
    setDoc(publicStats(hostDb), {
      eventId: 'public1',
      going: -1,
      interestCounts: {},
      updatedAt: serverTimestamp(),
    }),
  );

  // Anyone who may read the event may read its stats.
  await assertSucceeds(getDoc(publicStats(outsiderDb)));
  await assertFails(getDoc(publicStats(unauthenticatedDb)));
  await assertFails(getDoc(doc(outsiderDb, 'eventStats/private1')));
  await assertSucceeds(getDoc(doc(hostDb, 'eventStats/private1')));

  // A registrant applies +1/-1 deltas.
  await assertSucceeds(
    setDoc(
      publicStats(guestDb),
      {
        eventId: 'public1',
        going: increment(1),
        interestCounts: { 'Running & Fitness': increment(1) },
        updatedAt: serverTimestamp(),
      },
      { merge: true },
    ),
  );
  await assertSucceeds(
    setDoc(
      publicStats(guestDb),
      {
        eventId: 'public1',
        going: increment(-1),
        updatedAt: serverTimestamp(),
      },
      { merge: true },
    ),
  );
  await assertFails(
    setDoc(
      publicStats(guestDb),
      {
        eventId: 'public1',
        going: increment(2),
        updatedAt: serverTimestamp(),
      },
      { merge: true },
    ),
  );
  await assertFails(
    setDoc(publicStats(guestDb), {
      eventId: 'public1',
      going: 0,
      interestCounts: {},
      updatedAt: serverTimestamp(),
    }),
  );

  // No registration for the event: no writes.
  await assertFails(
    setDoc(
      publicStats(outsiderDb),
      {
        eventId: 'public1',
        going: increment(1),
        updatedAt: serverTimestamp(),
      },
      { merge: true },
    ),
  );
  await assertFails(deleteDoc(publicStats(hostDb)));
});

const hoursFromNow = (hours) => new Date(Date.now() + hours * 60 * 60 * 1000);

const timedEvent = (id, hostId, startHours, endHours, overrides = {}) => ({
  ...event(id, hostId, 'public'),
  start: hoursFromNow(startHours),
  end: hoursFromNow(endHours),
  ...overrides,
});

test('hosting team members may record their own presence only during the event', async () => {
  await environment.withSecurityRulesDisabled(async (context) => {
    const adminDb = context.firestore();
    await setDoc(
      doc(adminDb, 'events/live1'),
      timedEvent('live1', 'host1', -1, 2, { coHostIds: ['cohost1'] }),
    );
    await setDoc(doc(adminDb, 'events/later1'), timedEvent('later1', 'host1', 2, 4));
    await setDoc(doc(adminDb, 'events/past1'), timedEvent('past1', 'host1', -4, -2));
    await setDoc(
      doc(adminDb, 'events/cancelled1'),
      timedEvent('cancelled1', 'host1', -1, 2, { status: 'cancelled' }),
    );
  });
  const self = (eventId, userId, overrides = {}) => ({
    eventId,
    userId,
    arrivedAt: new Date(),
    scannedById: userId,
    passId: null,
    ...overrides,
  });
  const hostDb = environment.authenticatedContext('host1').firestore();
  const coHostDb = environment.authenticatedContext('cohost1').firestore();
  const guestDb = environment.authenticatedContext('guest1').firestore();

  // A self record never carries a pass.
  await assertFails(
    setDoc(
      doc(coHostDb, 'attendance/live1_cohost1'),
      self('live1', 'cohost1', { passId: 'pass_missing' }),
    ),
  );
  await assertSucceeds(setDoc(doc(hostDb, 'attendance/live1_host1'), self('live1', 'host1')));
  await assertSucceeds(
    setDoc(doc(coHostDb, 'attendance/live1_cohost1'), self('live1', 'cohost1')),
  );
  // Not on the team, or recording someone else without a pass.
  await assertFails(setDoc(doc(guestDb, 'attendance/live1_guest1'), self('live1', 'guest1')));
  await assertFails(
    setDoc(
      doc(hostDb, 'attendance/live1_guest1'),
      self('live1', 'guest1', { scannedById: 'host1' }),
    ),
  );
  // Outside the event window, or cancelled.
  await assertFails(setDoc(doc(hostDb, 'attendance/later1_host1'), self('later1', 'host1')));
  await assertFails(setDoc(doc(hostDb, 'attendance/past1_host1'), self('past1', 'host1')));
  await assertFails(
    setDoc(doc(hostDb, 'attendance/cancelled1_host1'), self('cancelled1', 'host1')),
  );
});

test('event updates follow the listing lifecycle', async () => {
  await environment.withSecurityRulesDisabled(async (context) => {
    const adminDb = context.firestore();
    await setDoc(
      doc(adminDb, 'events/upcoming1'),
      timedEvent('upcoming1', 'host1', 2, 4, { coHostIds: ['cohost1'] }),
    );
    await setDoc(
      doc(adminDb, 'events/live1'),
      timedEvent('live1', 'host1', -1, 2, { coHostIds: ['cohost1'] }),
    );
    await setDoc(doc(adminDb, 'events/past1'), timedEvent('past1', 'host1', -4, -2));
    await setDoc(
      doc(adminDb, 'events/cancelled1'),
      timedEvent('cancelled1', 'host1', 2, 4, { status: 'cancelled' }),
    );
  });
  const hostDb = environment.authenticatedContext('host1').firestore();
  const coHostDb = environment.authenticatedContext('cohost1').firestore();
  const ref = (db, id) => doc(db, `events/${id}`);

  // Before start: anything valid, including visibility and start.
  await assertSucceeds(
    updateDoc(ref(hostDb, 'upcoming1'), {
      visibility: 'private',
      start: hoursFromNow(3),
      title: 'Renamed session',
    }),
  );
  // Featuring is builder-only.
  await assertFails(updateDoc(ref(coHostDb, 'upcoming1'), { featuredOnProfile: true }));
  await assertSucceeds(updateDoc(ref(hostDb, 'upcoming1'), { featuredOnProfile: true }));

  // Started: visibility and start are fixed; other edits and cancelling work.
  await assertFails(updateDoc(ref(hostDb, 'live1'), { visibility: 'private' }));
  await assertFails(updateDoc(ref(hostDb, 'live1'), { start: hoursFromNow(-0.5) }));
  await assertSucceeds(updateDoc(ref(coHostDb, 'live1'), { venue: 'North gate' }));
  await assertSucceeds(updateDoc(ref(coHostDb, 'live1'), { status: 'cancelled' }));

  // Ended or cancelled: frozen, except the builder's featuring toggle.
  await assertFails(updateDoc(ref(hostDb, 'past1'), { title: 'Late rename' }));
  await assertFails(updateDoc(ref(hostDb, 'past1'), { status: 'cancelled' }));
  await assertSucceeds(updateDoc(ref(hostDb, 'past1'), { featuredOnProfile: true }));
  await assertFails(updateDoc(ref(hostDb, 'cancelled1'), { status: 'published' }));
  await assertFails(updateDoc(ref(hostDb, 'cancelled1'), { title: 'Back again' }));
});

test('an accepted co-host can add themselves to the hosting team', async () => {
  await environment.withSecurityRulesDisabled(async (context) => {
    const adminDb = context.firestore();
    await setDoc(doc(adminDb, 'events/upcoming1'), timedEvent('upcoming1', 'host1', 2, 4));
    await setDoc(doc(adminDb, 'invitations/inv1'), {
      id: 'inv1',
      eventId: 'upcoming1',
      inviteeId: 'cohost1',
      invitedById: 'host1',
      kind: 'coHost',
      status: 'accepted',
      createdAt: new Date(),
    });
    await setDoc(doc(adminDb, 'eventAccess/upcoming1_cohost1'), {
      eventId: 'upcoming1',
      userId: 'cohost1',
      invitationId: 'inv1',
    });
  });
  const coHostDb = environment.authenticatedContext('cohost1').firestore();
  const outsiderDb = environment.authenticatedContext('outsider1').firestore();

  await assertFails(
    updateDoc(doc(coHostDb, 'events/upcoming1'), {
      coHostIds: ['cohost1'],
      title: 'Taken over',
    }),
  );
  await assertFails(
    updateDoc(doc(outsiderDb, 'events/upcoming1'), { coHostIds: ['outsider1'] }),
  );
  await assertSucceeds(
    updateDoc(doc(coHostDb, 'events/upcoming1'), { coHostIds: ['cohost1'] }),
  );
});

test('co-host acceptance can atomically accept the invite and join the event', async () => {
  await environment.withSecurityRulesDisabled(async (context) => {
    const adminDb = context.firestore();
    await setDoc(doc(adminDb, 'events/upcoming1'), timedEvent('upcoming1', 'host1', 2, 4));
    await setDoc(doc(adminDb, 'invitations/inv1'), {
      id: 'inv1',
      eventId: 'upcoming1',
      inviteeId: 'cohost1',
      invitedById: 'host1',
      kind: 'coHost',
      status: 'sent',
      createdAt: new Date(),
    });
    await setDoc(doc(adminDb, 'eventAccess/upcoming1_cohost1'), {
      eventId: 'upcoming1',
      userId: 'cohost1',
      invitationId: 'inv1',
    });
  });
  const coHostDb = environment.authenticatedContext('cohost1').firestore();
  const batch = writeBatch(coHostDb);
  batch.update(doc(coHostDb, 'invitations/inv1'), { status: 'accepted' });
  batch.set(
    doc(coHostDb, 'eventAccess/upcoming1_cohost1'),
    {
      eventId: 'upcoming1',
      userId: 'cohost1',
      invitationId: 'inv1',
    },
    { merge: true },
  );
  batch.update(doc(coHostDb, 'events/upcoming1'), {
    coHostIds: ['cohost1'],
  });
  await assertSucceeds(batch.commit());
});

test('requests cannot be approved once the event has started', async () => {
  const pending = (eventId, userId) => ({
    id: `reg_${eventId}_${userId}`,
    eventId,
    userId,
    status: 'pending',
    requestedAt: new Date(),
    decidedAt: null,
    passId: null,
  });
  await environment.withSecurityRulesDisabled(async (context) => {
    const adminDb = context.firestore();
    await setDoc(doc(adminDb, 'events/live1'), timedEvent('live1', 'host1', -1, 2));
    await setDoc(
      doc(adminDb, 'registrations/reg_live1_guest1'),
      pending('live1', 'guest1'),
    );
    await setDoc(
      doc(adminDb, 'registrations/reg_live1_guest2'),
      pending('live1', 'guest2'),
    );
  });
  const hostDb = environment.authenticatedContext('host1').firestore();

  const approval = writeBatch(hostDb);
  approval.set(doc(hostDb, 'passes/pass_live'), {
    id: 'pass_live',
    token: 'CARPS-late-token',
    eventId: 'live1',
    userId: 'guest1',
    registrationId: 'reg_live1_guest1',
    issuedAt: new Date(),
    revoked: false,
  });
  approval.set(doc(hostDb, 'registrations/reg_live1_guest1'), {
    ...pending('live1', 'guest1'),
    status: 'approved',
    decidedAt: new Date(),
    passId: 'pass_live',
  });
  await assertFails(approval.commit());

  await assertSucceeds(
    updateDoc(doc(hostDb, 'registrations/reg_live1_guest2'), {
      status: 'declined',
      decidedAt: new Date(),
    }),
  );
});
