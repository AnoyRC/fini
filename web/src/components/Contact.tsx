import { site } from "@/lib/site";

/** How to reach fini, or a plain note that the address is still to come. */
export function Contact() {
  if (site.contactEmail) {
    return (
      <p>
        Write to <a href={`mailto:${site.contactEmail}`}>{site.contactEmail}</a>.
      </p>
    );
  }
  return <p>A contact address will be listed here before fini is released.</p>;
}
