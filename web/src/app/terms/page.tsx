import type { Metadata } from "next";
import { Contact } from "@/components/Contact";
import { LegalPage } from "@/components/LegalPage";

export const metadata: Metadata = {
  title: "Terms of use · fini",
  description: "The terms for using fini and fini Pro.",
};

export default function Terms() {
  return (
    <LegalPage
      title="Terms of use"
      summary="These terms cover the fini app and fini Pro. By using fini you agree to them. Our privacy policy explains what happens to your data."
    >
      <h2>The app</h2>
      <p>
        fini is a budget planner. It works out what&rsquo;s left from the figures you give it: what&rsquo;s in your
        bank, what you earn, what you owe and what you spend. It does not connect to your bank or check those figures.
      </p>
      <p>
        fini is licensed to you through the App Store, under Apple&rsquo;s standard licence agreement for apps, as
        well as these terms.
      </p>

      <h2>Not financial advice</h2>
      <p>
        Nothing in fini is financial, tax or investment advice. Its numbers are only as good as what you enter, so
        check anything important before you rely on it.
      </p>

      <h2>Accounts</h2>
      <p>
        You don&rsquo;t need an account to use fini. If you make one, keep your Apple or Google sign-in secure, since
        it is how fini knows it is you. You can delete your account at any time in the app, under Account.
      </p>

      <h2>fini Pro</h2>
      <ul>
        <li>fini Pro is a subscription that backs up your data and keeps your devices in step.</li>
        <li>
          Payment is taken by Apple, through your Apple Account, when you confirm the purchase. The price and length
          are shown in the app before you buy.
        </li>
        <li>
          It renews automatically unless you turn renewal off at least 24 hours before the current period ends. You
          can manage or cancel it in your App Store account settings.
        </li>
        <li>Refunds are handled by Apple, under Apple&rsquo;s rules.</li>
        <li>
          If fini Pro ends, syncing stops, and the copy on our server is kept for one month before it is deleted.
          Everything stays on your devices.
        </li>
      </ul>

      <h2>Your data</h2>
      <p>
        What you enter is yours. You give us only the permission we need to store and return it, so fini Pro can back
        it up and keep your devices in step. We work to keep the service running and your data safe, but no backup
        is perfect, so keep anything you can&rsquo;t afford to lose somewhere else too.
      </p>

      <h2>Fair use</h2>
      <p>
        Don&rsquo;t try to get into other people&rsquo;s accounts, overload or disrupt fini&rsquo;s server, or get
        round fini Pro without paying.
      </p>

      <h2>Changes to fini</h2>
      <p>
        We keep improving fini, and features may change. If fini Pro were ever withdrawn, the app would keep working
        with the data on your devices.
      </p>

      <h2>No guarantees</h2>
      <p>
        fini is provided as it is. As far as the law allows, we make no promises beyond those in these terms, and we
        are not responsible for losses that come from relying on fini&rsquo;s figures or from the service being
        unavailable. Nothing here takes away rights you have by law that can&rsquo;t be given up.
      </p>

      <h2>Changes to these terms</h2>
      <p>
        If these terms change, the new version will be posted here with a new date. Continuing to use fini after that
        means you accept the new version.
      </p>

      <h2>Contact</h2>
      <Contact />
    </LegalPage>
  );
}
