import type { Metadata } from "next";
import { Contact } from "@/components/Contact";
import { LegalPage } from "@/components/LegalPage";

export const metadata: Metadata = {
  title: "Privacy policy · fini",
  description: "What fini keeps, where, for how long, and who else sees it.",
};

export default function Privacy() {
  return (
    <LegalPage
      title="Privacy policy"
      summary="fini works without an account, and then everything stays on your device. This page says what changes if you sign in or subscribe to fini Pro."
    >
      <h2>Without an account</h2>
      <p>
        Everything you enter (your balance, income, bills, spending, cards, trips and the people you split with) is
        stored on your iPhone, iPad or Mac and nowhere else. fini does not send it to us. Reminders are scheduled on
        the device itself.
      </p>
      <p>
        One exception: in builds where fini Pro can be bought, the app starts RevenueCat, the service that handles
        subscriptions. When it starts, it gives RevenueCat a random ID and basic facts about the device and the app
        version. None of your entries are sent.
      </p>

      <h2>If you sign in</h2>
      <p>Signing in is optional. When you sign in with Apple or Google, fini&rsquo;s server keeps:</p>
      <ul>
        <li>the ID Apple or Google gives us for you, which is how we recognise you next time;</li>
        <li>
          the email address and name they share, if any. Apple may give a private relay address instead of your real
          one;
        </li>
        <li>
          for each signed-in device, whether it is an iPhone, iPad or Mac, and when it last checked in. We never
          collect the device&rsquo;s name;
        </li>
        <li>
          for Apple sign-ins, a token from Apple, stored encrypted. It is used for one thing only: telling Apple to
          end fini&rsquo;s access when you delete your account.
        </li>
      </ul>
      <p>
        Your account ID is also given to RevenueCat, so a subscription is filed under your account rather than one
        device. Your email address is not.
      </p>

      <h2>If you subscribe to fini Pro</h2>
      <p>
        fini Pro backs up your data and keeps your devices in step. To do that, fini&rsquo;s server holds a copy of
        what you have entered: your entries, rules, cards, trips, people, categories and settings.
      </p>
      <ul>
        <li>
          <strong>How it is protected.</strong> It travels over an encrypted connection and is stored encrypted by our
          database provider. It is not end-to-end encrypted, which means the people who run fini&rsquo;s server could
          read it. We do not sell it, show it to advertisers or use it to profile you.
        </li>
        <li>
          <strong>Payment.</strong> Apple takes the payment through the App Store. We never see your card details.
          RevenueCat tells our server whether your subscription is active.
        </li>
      </ul>

      <h2>How long things are kept</h2>
      <ul>
        <li>
          <strong>When fini Pro ends,</strong> the server keeps your synced copy for one month, in case you subscribe
          again. After that it is deleted. Your devices keep their own data, and if you subscribe again later they
          send it back.
        </li>
        <li>
          <strong>When you delete an entry,</strong> the server removes what it said (the amount, note, date and so
          on) one month later. A short record that it was deleted stays, so your other devices delete it too. Deleted
          cards, people, trips, rules and categories are kept while your account exists, because entries you still
          have may point at them.
        </li>
        <li>
          <strong>Signed-out devices</strong> are forgotten one month after signing out.
        </li>
        <li>
          <strong>When you delete your account</strong> (in the app, under Account), the server deletes your account,
          your sign-ins, your devices and your synced copy straight away, and asks Apple to end fini&rsquo;s access if
          you signed in with Apple. What is on your devices stays until you erase it there. Apple and RevenueCat keep
          records of purchases under their own policies.
        </li>
      </ul>

      <h2>Who else is involved</h2>
      <ul>
        <li>
          <strong>Apple</strong> and <strong>Google</strong>, if you sign in with them.
        </li>
        <li>
          <strong>Apple</strong> for App Store payments, and <strong>RevenueCat</strong> for subscription status.
        </li>
        <li>
          <strong>Neon</strong>, which hosts fini&rsquo;s database.
        </li>
      </ul>
      <p>
        To slow down abuse, fini&rsquo;s server keeps your IP address in memory for about a minute while counting
        requests, and doesn&rsquo;t store it. The company that hosts the server may keep its own standard access
        logs.
      </p>

      <h2>This website</h2>
      <p>This site sets no cookies and runs no analytics or advertising.</p>

      <h2>Changes</h2>
      <p>If this policy changes, the new version will be posted here with a new date.</p>

      <h2>Contact</h2>
      <Contact />
    </LegalPage>
  );
}
